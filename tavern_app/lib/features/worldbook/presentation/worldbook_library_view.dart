import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/domain/portrait_media.dart';
import '../domain/worldbook_package.dart';
import 'import_worldbook_screen.dart';
import 'worldbook_controller.dart';
import 'widgets/worldbook_diagnostics_dialog.dart';
import 'widgets/worldbook_editor_dialog.dart';

enum _WorldbookSortMode { recommended, popular, mostEntries }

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
  String? _selectedTag;
  _WorldbookSortMode _sortMode = _WorldbookSortMode.recommended;
  final _searchCtrl = TextEditingController();

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _openImportWorldbook() async {
    final router = GoRouter.maybeOf(context);
    if (router != null) {
      await router.push('/import-worldbook');
    } else {
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const ImportWorldbookScreen(),
        ),
      );
    }
    if (!mounted) return;
    await ref.read(worldbookLibraryProvider.notifier).syncFromServer();
  }

  Future<bool> _confirmAndRemoveBook(
    BuildContext hostCtx,
    WorldbookPackageModel targetBook,
    String userId, {
    void Function(bool)? setBusy,
  }) async {
    final isPrivate = targetBook.isPrivate;
    final confirmed = await showDialog<bool>(
      context: hostCtx,
      builder: (ctx) => AlertDialog(
        title: Text(
          isPrivate
              ? '删除世界书《${targetBook.title}》？'
              : '移出世界书《${targetBook.title}》？',
        ),
        content: Text(
          isPrivate
              ? '此世界书为你的个人导入设定集，删除后将从账号书库彻底移除，并自动从已绑定的角色会话中解绑，且无法恢复。'
              : '将从你的「账号已领」书库移出，并自动从已绑定的角色会话中解绑。若以后还需要，可随时在公共书库重新免费领取。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('worldbook_confirm_delete_btn'),
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(isPrivate ? '确认删除' : '确认移出'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted || !context.mounted) return false;

    final messenger = ScaffoldMessenger.of(context);
    setBusy?.call(true);
    try {
      final deletedPermanently = await ref
          .read(worldbookLibraryProvider.notifier)
          .removePersonalWorldbook(
            userId: userId,
            bookId: targetBook.id,
          );
      if (messenger.mounted) {
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              deletedPermanently
                  ? '已彻底删除世界书《${targetBook.title}》'
                  : '已从账号书库移出《${targetBook.title}》',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      }
      return true;
    } catch (e) {
      setBusy?.call(false);
      if (messenger.mounted) {
        messenger.showSnackBar(
          SnackBar(content: Text('删除失败：$e')),
        );
      }
      return false;
    }
  }

  Future<WorldbookPackageModel> _ensureBookEntriesLoaded(
    WorldbookPackageModel book,
  ) async {
    if (book.entriesLoaded ||
        book.entries.isNotEmpty ||
        book.effectiveEntriesCount == 0) {
      return book;
    }
    final loaded =
        await ref.read(worldbookLibraryProvider.notifier).loadBookDetail(book.id);
    return loaded ?? book;
  }

  Future<WorldbookPackageModel?> _openBookEditor(
    BuildContext hostCtx,
    WorldbookPackageModel book,
    String userId, {
    String? focusEntryId,
  }) async {
    final loaded = await _ensureBookEntriesLoaded(book);
    if (!hostCtx.mounted) return null;
    return showWorldbookEditorDialog(
      hostCtx,
      book: loaded,
      userId: userId,
      focusEntryId: focusEntryId,
    );
  }

  Future<void> _openBookDiagnostics(
    BuildContext hostCtx,
    WorldbookPackageModel book,
    String userId, {
    ValueChanged<WorldbookPackageModel>? onBookUpdated,
  }) async {
    final loaded = await _ensureBookEntriesLoaded(book);
    if (!hostCtx.mounted) return;
    await showWorldbookDiagnosticsDialog(
      hostCtx,
      book: loaded,
      onEditEntry: (entryId) async {
        if (!hostCtx.mounted) return;
        final updated = await _openBookEditor(
          hostCtx,
          loaded,
          userId,
          focusEntryId: entryId,
        );
        if (updated != null) {
          onBookUpdated?.call(updated);
        }
      },
    );
  }

  void _showBookDetailSheet(
    BuildContext context,
    WorldbookPackageModel book,
    String userId,
    bool isOwned,
  ) {
    final tokens = context.tavernTokens;
    final prefs = ref.read(uiPreferencesProvider);
    final isDesktop = isDesktopTavernLayout(context);
    final needsLazyLoad = !book.entriesLoaded &&
        book.entries.isEmpty &&
        book.effectiveEntriesCount > 0;
    Future<WorldbookPackageModel?>? detailFuture;
    if (needsLazyLoad) {
      detailFuture =
          ref.read(worldbookLibraryProvider.notifier).loadBookDetail(book.id);
    }

    Widget buildDetailBody(
      BuildContext sheetCtx,
      WorldbookPackageModel activeBook,
      bool activeOwned,
      bool loadingEntries,
      bool loadFailed,
      bool busyAction,
      VoidCallback? onRetryLoad,
      VoidCallback? onDownloadTap,
      VoidCallback? onDeleteTap,
      VoidCallback? onOpenDiagnoseTap,
      VoidCallback? onOpenEditTap,
      ScrollController? scrollCtrl,
    ) {
      final titleSize = isDesktop ? 19.0 : 17.0;
      final metaSize = isDesktop ? 13.0 : 12.2;
      final summarySize = isDesktop ? 14.0 : 13.5;
      final tagSize = isDesktop ? 12.0 : 11.2;
      final entryTitleSize = isDesktop ? 14.5 : 13.5;
      final entryBadgeSize = isDesktop ? 11.8 : 11.0;
      final entryKwSize = isDesktop ? 12.6 : 11.8;
      final entryContentSize = isDesktop ? 13.5 : 12.6;

      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!isDesktop) ...[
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
          ] else ...[
            Row(
              children: [
                Icon(
                  Icons.auto_stories_rounded,
                  size: 18,
                  color: activeBook.accentColor,
                ),
                const SizedBox(width: 8),
                Text(
                  '世界书卷详情',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: tokens.secondaryText,
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: '关闭',
                  visualDensity: VisualDensity.compact,
                  onPressed: () => Navigator.of(sheetCtx).pop(),
                  icon: Icon(
                    Icons.close_rounded,
                    size: 20,
                    color: tokens.secondaryText,
                  ),
                ),
              ],
            ),
            Divider(height: 14, color: tokens.glassBorder),
          ],
          Expanded(
            child: ListView(
              controller: scrollCtrl,
              padding: EdgeInsets.only(top: isDesktop ? 6 : 0, bottom: 8),
              children: [
                // 顶部封面与标题概要
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: SizedBox(
                        width: isDesktop ? 96 : 82,
                        height: isDesktop ? 128 : 108,
                        child: TavernPortraitImage(
                          source: activeBook.coverAsset,
                          maxDecodeWidth: 320,
                          alignment: const Alignment(0, -0.35),
                        ),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            activeBook.title,
                            style: TextStyle(
                              fontSize: titleSize,
                              fontWeight: FontWeight.w700,
                              height: 1.3,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '发布者：${activeBook.author} · ${activeBook.downloadsCount} 次获取',
                            style: TextStyle(
                              fontSize: metaSize,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: activeBook.tags.map((t) {
                              return Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3.5,
                                ),
                                decoration: BoxDecoration(
                                  color: activeBook.accentColor
                                      .withOpacityCompat(0.15),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  t,
                                  style: TextStyle(
                                    fontSize: tagSize,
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
                const SizedBox(height: 16),
                Text(
                  activeBook.summary,
                  style: TextStyle(
                    fontSize: summarySize,
                    height: 1.58,
                    color: tokens.primaryText,
                  ),
                ),
                if (activeBook.bundledCharacter != null) ...[
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: activeBook.accentColor.withOpacityCompat(0.11),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: activeBook.accentColor.withOpacityCompat(0.32),
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          Icons.card_giftcard_rounded,
                          size: 19,
                          color: activeBook.accentColor,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            '附赠配套角色酒馆：「${activeBook.bundledCharacter!.name}」（下载新书时自动同步至首页书架）',
                            style: TextStyle(
                              fontSize: isDesktop ? 13.0 : 12.2,
                              fontWeight: FontWeight.w600,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 20),
                Text(
                  '收录世界书词条 (${activeBook.effectiveEntriesCount})',
                  style: TextStyle(
                    fontSize: isDesktop ? 14.5 : 13.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.secondaryText,
                  ),
                ),
                const SizedBox(height: 10),
                if (loadingEntries)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 24,
                          height: 24,
                          child: CircularProgressIndicator(strokeWidth: 2.2),
                        ),
                        const SizedBox(height: 10),
                        Text(
                          '正在拉取词条详情…',
                          style: TextStyle(
                            fontSize: 12.2,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  )
                else if (loadFailed)
                  Container(
                    key: const Key('worldbook_detail_error_card'),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: tokens.primaryText.withOpacityCompat(0.045),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.redAccent.withOpacityCompat(0.45),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 19,
                          color: Colors.redAccent,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            '词条明细加载失败，请检查网络后重试',
                            style: TextStyle(
                              fontSize: 12.6,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        if (onRetryLoad != null)
                          TextButton(
                            onPressed: onRetryLoad,
                            child: const Text('重试'),
                          ),
                      ],
                    ),
                  )
                else
                  ...activeBook.entries.map((entry) {
                    return Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(13),
                      decoration: BoxDecoration(
                        color: tokens.primaryText.withOpacityCompat(0.045),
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
                                    fontSize: entryTitleSize,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 2.5,
                                ),
                                decoration: BoxDecoration(
                                  color: tokens.accent.withOpacityCompat(0.14),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  entry.isConstant ? '常驻设定' : '关键词触发',
                                  style: TextStyle(
                                    fontSize: entryBadgeSize,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.accent,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 5),
                          Text(
                            '关键词：${entry.keywords}',
                            style: TextStyle(
                              fontSize: entryKwSize,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 7),
                          Text(
                            entry.content,
                            style: TextStyle(
                              fontSize: entryContentSize,
                              height: 1.52,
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
          const SizedBox(height: 12),
          LayoutBuilder(
            builder: (btnCtx, box) {
              final compactBar = box.maxWidth < 460;
              final diagnoseBtn = OutlinedButton.icon(
                key: const Key('worldbook_open_diagnostics_btn'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: activeBook.accentColor,
                  side: BorderSide(
                    color: activeBook.accentColor.withOpacityCompat(0.5),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: loadingEntries ? null : onOpenDiagnoseTap,
                icon: const Icon(Icons.health_and_safety_outlined, size: 17),
                label: Text(
                  compactBar ? '检测与模拟' : '体检检测',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              );
              final editBtn = OutlinedButton.icon(
                key: const Key('worldbook_open_editor_btn'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: tokens.primaryText,
                  side: BorderSide(
                    color: tokens.glassBorder.withOpacityCompat(0.85),
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                onPressed: loadingEntries ? null : onOpenEditTap,
                icon: const Icon(Icons.edit_note_rounded, size: 18),
                label: Text(
                  activeBook.effectiveCanEdit ? '编辑词条' : '克隆编辑',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13.0,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              );
              final primaryActionBtn = activeOwned
                  ? OutlinedButton.icon(
                      key: const Key('worldbook_detail_delete_btn'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.redAccent,
                        backgroundColor:
                            Colors.redAccent.withOpacityCompat(0.10),
                        side: BorderSide(
                          color: Colors.redAccent.withOpacityCompat(0.45),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: busyAction ? null : onDeleteTap,
                      icon: busyAction
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.redAccent,
                              ),
                            )
                          : const Icon(
                              Icons.delete_outline_rounded,
                              size: 18,
                            ),
                      label: Text(
                        busyAction
                            ? (activeBook.isPrivate ? '正在删除…' : '正在移出…')
                            : (activeBook.isPrivate ? '删除世界书' : '从书库移出'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.8,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    )
                  : FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: activeBook.accentColor,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: busyAction ? null : onDownloadTap,
                      icon: busyAction
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.download_rounded,
                              size: 18,
                            ),
                      label: Text(
                        busyAction ? '正在下载到账号…' : '免费下载到我的账号',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 13.8,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    );

              if (compactBar) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: SizedBox(height: 40, child: diagnoseBtn),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SizedBox(height: 40, child: editBtn),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    SizedBox(height: 44, child: primaryActionBtn),
                  ],
                );
              }
              return Row(
                children: [
                  SizedBox(height: 44, child: diagnoseBtn),
                  const SizedBox(width: 8),
                  SizedBox(height: 44, child: editBtn),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SizedBox(height: 44, child: primaryActionBtn),
                  ),
                ],
              );
            },
          ),
        ],
      );
    }

    Future<void> confirmAndDownload(
      BuildContext hostCtx,
      WorldbookPackageModel activeBook,
      void Function(bool) setDownloading,
    ) async {
      final constantCnt = activeBook.entries.where((e) => e.isConstant).length;
      final dynamicCnt = activeBook.entries.length - constantCnt;
      final entrySummary = activeBook.entries.isNotEmpty
          ? '共 ${activeBook.effectiveEntriesCount} 条设定（常驻 $constantCnt 条，关键词触发 $dynamicCnt 条）'
          : '共 ${activeBook.effectiveEntriesCount} 条世界观设定';
      final charNote = activeBook.bundledCharacter != null
          ? '\n附赠角色酒馆：「${activeBook.bundledCharacter!.name}」将同步加入书架'
          : '';
      final confirmed = await showDialog<bool>(
        context: hostCtx,
        builder: (ctx) => AlertDialog(
          title: Text('确认下载《${activeBook.title}》'),
          content: Text(
            '$entrySummary$charNote\n\n下载后可在任意角色聊天右侧抽屉按需启用或叠加挂载，是否继续？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('确认下载'),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted || !context.mounted || !hostCtx.mounted) {
        return;
      }
      final messenger = ScaffoldMessenger.of(context);
      setDownloading(true);
      try {
        final res = await ref
            .read(worldbookLibraryProvider.notifier)
            .downloadToAccount(
              userId: userId,
              bookId: activeBook.id,
            );
        if (hostCtx.mounted) {
          Navigator.pop(hostCtx);
        }
        if (!messenger.mounted) return;
        messenger.hideCurrentSnackBar();
        messenger.showSnackBar(
          SnackBar(
            content: Text(
              res.addedCharacter
                  ? '已免费下载《${activeBook.title}》，配套角色「${res.characterName}」已加入你的书架！'
                  : '已免费下载《${activeBook.title}》到你的账号，可在任意聊天右侧抽屉开启！',
            ),
            duration: const Duration(seconds: 2),
          ),
        );
      } catch (e) {
        if (hostCtx.mounted) setDownloading(false);
        if (messenger.mounted) {
          messenger.showSnackBar(
            SnackBar(content: Text('下载失败：$e')),
          );
        }
      }
    }

    if (isDesktop) {
      var downloading = false;
      WorldbookPackageModel? editedBook;
      var activeOwned = isOwned;
      showDialog<void>(
        context: context,
        builder: (dialogCtx) {
          return StatefulBuilder(
            builder: (dialogCtx, setDialogState) {
              return Dialog(
                backgroundColor: Colors.transparent,
                insetPadding: const EdgeInsets.symmetric(
                  horizontal: 28,
                  vertical: 28,
                ),
                child: ConstrainedBox(
                  constraints:
                      const BoxConstraints(maxWidth: 680, maxHeight: 740),
                  child: FutureBuilder<WorldbookPackageModel?>(
                    future: detailFuture,
                    builder: (_, snap) {
                      final activeBook = editedBook ?? snap.data ?? book;
                      final loadingEntries = editedBook == null &&
                          needsLazyLoad &&
                          snap.connectionState == ConnectionState.waiting;
                      final loadFailed = editedBook == null &&
                          needsLazyLoad &&
                          snap.connectionState == ConnectionState.done &&
                          (snap.hasError ||
                              (snap.data == null &&
                                  activeBook.entries.isEmpty));
                      return Container(
                        key: const Key('worldbook_detail_dialog'),
                        decoration: BoxDecoration(
                          color: tokens.surfaceElevated.withOpacityCompat(0.96),
                          borderRadius: BorderRadius.circular(22),
                          border: Border.all(
                            color: tokens.isDark
                                ? Colors.white.withOpacityCompat(0.12)
                                : tokens.glassBorder,
                            width: 0.9,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacityCompat(
                                tokens.isDark ? 0.44 : 0.16,
                              ),
                              blurRadius: 34,
                              offset: const Offset(0, 14),
                            ),
                          ],
                        ),
                        padding: const EdgeInsets.fromLTRB(22, 16, 22, 18),
                        child: buildDetailBody(
                          dialogCtx,
                          activeBook,
                          activeOwned,
                          loadingEntries,
                          loadFailed,
                          downloading,
                          () {
                            setDialogState(() {
                              detailFuture = ref
                                  .read(worldbookLibraryProvider.notifier)
                                  .loadBookDetail(book.id);
                            });
                          },
                          () => confirmAndDownload(
                            dialogCtx,
                            activeBook,
                            (val) {
                              if (dialogCtx.mounted) {
                                setDialogState(() => downloading = val);
                              }
                            },
                          ),
                          () async {
                            final removed = await _confirmAndRemoveBook(
                              dialogCtx,
                              activeBook,
                              userId,
                              setBusy: (val) {
                                if (dialogCtx.mounted) {
                                  setDialogState(() => downloading = val);
                                }
                              },
                            );
                            if (removed && dialogCtx.mounted) {
                              Navigator.pop(dialogCtx);
                            }
                          },
                          () => _openBookDiagnostics(
                            dialogCtx,
                            activeBook,
                            userId,
                            onBookUpdated: (updated) {
                              if (!dialogCtx.mounted) return;
                              setDialogState(() {
                                editedBook = updated;
                                activeOwned = true;
                              });
                            },
                          ),
                          () async {
                            final updated = await _openBookEditor(
                              dialogCtx,
                              activeBook,
                              userId,
                            );
                            if (updated != null && dialogCtx.mounted) {
                              setDialogState(() {
                                editedBook = updated;
                                activeOwned = true;
                              });
                            }
                          },
                          null,
                        ),
                      );
                    },
                  ),
                ),
              );
            },
          );
        },
      );
      return;
    }

    var downloading = false;
    WorldbookPackageModel? editedBook;
    var activeOwned = isOwned;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) {
        return StatefulBuilder(
          builder: (sheetCtx, setSheetState) {
            return FutureBuilder<WorldbookPackageModel?>(
              future: detailFuture,
              builder: (_, snap) {
                final activeBook = editedBook ?? snap.data ?? book;
                final loadingEntries = editedBook == null &&
                    needsLazyLoad &&
                    snap.connectionState == ConnectionState.waiting;
                final loadFailed = editedBook == null &&
                    needsLazyLoad &&
                    snap.connectionState == ConnectionState.done &&
                    (snap.hasError ||
                        (snap.data == null && activeBook.entries.isEmpty));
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
                        child: buildDetailBody(
                          sheetCtx,
                          activeBook,
                          activeOwned,
                          loadingEntries,
                          loadFailed,
                          downloading,
                          () {
                            setSheetState(() {
                              detailFuture = ref
                                  .read(worldbookLibraryProvider.notifier)
                                  .loadBookDetail(book.id);
                            });
                          },
                          () => confirmAndDownload(
                            sheetCtx,
                            activeBook,
                            (val) {
                              if (sheetCtx.mounted) {
                                setSheetState(() => downloading = val);
                              }
                            },
                          ),
                          () async {
                            final removed = await _confirmAndRemoveBook(
                              sheetCtx,
                              activeBook,
                              userId,
                              setBusy: (val) {
                                if (sheetCtx.mounted) {
                                  setSheetState(() => downloading = val);
                                }
                              },
                            );
                            if (removed && sheetCtx.mounted) {
                              Navigator.pop(sheetCtx);
                            }
                          },
                          () => _openBookDiagnostics(
                            sheetCtx,
                            activeBook,
                            userId,
                            onBookUpdated: (updated) {
                              if (!sheetCtx.mounted) return;
                              setSheetState(() {
                                editedBook = updated;
                                activeOwned = true;
                              });
                            },
                          ),
                          () async {
                            final updated = await _openBookEditor(
                              sheetCtx,
                              activeBook,
                              userId,
                            );
                            if (updated != null && sheetCtx.mounted) {
                              setSheetState(() {
                                editedBook = updated;
                                activeOwned = true;
                              });
                            }
                          },
                          scrollCtrl,
                        ),
                      ),
                    );
                  },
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

    final ownedBooks = libState.booksForUser(userId);
    final ownedCount = ownedBooks.length;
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

    final baseBooks = _onlyOwned ? ownedBooks : sectionBooks;

    // 统计当前书库高频标签（供桌面端控制台杂志风标签带快捷筛选）
    final tagCounter = <String, int>{};
    for (final book in baseBooks) {
      for (final rawTag in book.tags) {
        final t = rawTag.trim();
        if (t.isNotEmpty) {
          tagCounter[t] = (tagCounter[t] ?? 0) + 1;
        }
      }
    }
    final sortedTags = tagCounter.entries.toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });
    final topTags = sortedTags.take(10).toList();
    final activeTag =
        (_selectedTag != null && tagCounter.containsKey(_selectedTag))
            ? _selectedTag
            : null;

    final books = baseBooks.where((b) {
      if (activeTag != null && !b.tags.contains(activeTag)) return false;
      if (q.isEmpty) return true;
      return b.title.toLowerCase().contains(q) ||
          b.summary.toLowerCase().contains(q) ||
          b.tags.any((t) => t.toLowerCase().contains(q));
    }).toList();

    switch (_sortMode) {
      case _WorldbookSortMode.popular:
        books.sort((a, b) => b.downloadsCount.compareTo(a.downloadsCount));
      case _WorldbookSortMode.mostEntries:
        books.sort(
          (a, b) => b.effectiveEntriesCount.compareTo(a.effectiveEntriesCount),
        );
      case _WorldbookSortMode.recommended:
        break;
    }

    final sectionChipLabel = userGender == 'female'
        ? '女生书库 (${sectionBooks.length})'
        : userGender == 'male'
            ? '男生书库 (${sectionBooks.length})'
            : '全部书库 (${sectionBooks.length})';

    final isDesktop = isDesktopTavernLayout(context);
    final isTablet = isTabletTavernLayout(context);
    final useGrid = isTabletOrDesktopLayout(context);
    final hPad = isDesktop ? 6.0 : (isTablet ? 22.0 : 18.0);

    Future<void> handleDownload(WorldbookPackageModel book) async {
      final messenger = ScaffoldMessenger.of(context);
      final res =
          await ref.read(worldbookLibraryProvider.notifier).downloadToAccount(
                userId: userId,
                bookId: book.id,
              );
      messenger.hideCurrentSnackBar();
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
    }

    return CustomScrollView(
      physics: const BouncingScrollPhysics(
        parent: AlwaysScrollableScrollPhysics(),
      ),
      cacheExtent: 680,
      slivers: [
        if (isDesktop)
          // 桌面端：一体化高定书库控制台（分段筛选轨 + 紧凑搜索胶囊 + 排序与计数 + 轻琉璃标签带）
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(hPad, 2, hPad, 16),
              child: _DesktopWorldbookConsole(
                tokens: tokens,
                sectionLabel: sectionChipLabel,
                ownedCount: ownedCount,
                totalMatched: books.length,
                onlyOwned: _onlyOwned,
                onSelectOwned: (owned) => setState(() => _onlyOwned = owned),
                searchController: _searchCtrl,
                searchQuery: _searchQuery,
                onSearchChanged: (v) => setState(() => _searchQuery = v),
                onClearSearch: () {
                  _searchCtrl.clear();
                  setState(() => _searchQuery = '');
                },
                sortMode: _sortMode,
                onCycleSort: () => setState(() {
                  _sortMode = switch (_sortMode) {
                    _WorldbookSortMode.recommended => _WorldbookSortMode.popular,
                    _WorldbookSortMode.popular =>
                      _WorldbookSortMode.mostEntries,
                    _WorldbookSortMode.mostEntries =>
                      _WorldbookSortMode.recommended,
                  };
                }),
                topTags: topTags,
                selectedTag: activeTag,
                onSelectTag: (tag) => setState(() => _selectedTag = tag),
                onImportWorldbook: _openImportWorldbook,
              ),
            ),
          )
        else ...[
          // 移动端 & 平板竖屏：单行紧凑圆角胶囊筛选栏 + 醒目「导入世界书」主按钮 + 搜索栏
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 10),
              child: Row(
                children: [
                  Expanded(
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
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    key: const Key('worldbook_import_btn'),
                    style: FilledButton.styleFrom(
                      backgroundColor: tokens.accent,
                      foregroundColor: Colors.white,
                      visualDensity: VisualDensity.compact,
                      minimumSize: const Size(0, 34),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 11,
                        vertical: 0,
                      ),
                      shape: const StadiumBorder(),
                      elevation: 1,
                    ),
                    onPressed: _openImportWorldbook,
                    icon: const Icon(Icons.upload_file_rounded, size: 15),
                    label: const Text(
                      '导入世界书',
                      style: TextStyle(
                        fontSize: 12.2,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 12),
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
                              color:
                                  tokens.secondaryText.withOpacityCompat(0.75),
                            ),
                            border: InputBorder.none,
                          ),
                        ),
                      ),
                      if (_searchQuery.isNotEmpty)
                        Tooltip(
                          message: '清空搜索',
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () {
                                _searchCtrl.clear();
                                setState(() => _searchQuery = '');
                              },
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: Icon(
                                  Icons.cancel_rounded,
                                  size: 16,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],

        // 醒目自定义导入世界书快捷横幅（全端一眼可见，支持 ST JSON 上传与粘贴）
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, isDesktop ? 14 : 12),
            child: _WorldbookImportCalloutBanner(
              tokens: tokens,
              isDesktop: isDesktop,
              onImport: _openImportWorldbook,
            ),
          ),
        ),

        // 书库列表
        if (books.isEmpty)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 64, 28, 28),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        color: tokens.accent.withOpacityCompat(0.12),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        _onlyOwned
                            ? Icons.auto_stories_outlined
                            : Icons.search_off_rounded,
                        size: 28,
                        color: tokens.accent,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Text(
                      _onlyOwned ? '当前账号暂无已领或导入的世界书，可免费领取或直接导入自定义世界书' : '暂无匹配的世界书',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: isDesktop ? 14.5 : 13.5,
                        color: tokens.secondaryText,
                      ),
                    ),
                    if (_onlyOwned) ...[
                      const SizedBox(height: 14),
                      FilledButton.icon(
                        key: const Key('worldbook_empty_import_btn'),
                        style: FilledButton.styleFrom(
                          backgroundColor: tokens.accent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 18,
                            vertical: 11,
                          ),
                        ),
                        onPressed: _openImportWorldbook,
                        icon: const Icon(Icons.upload_file_rounded, size: 18),
                        label: const Text(
                          '导入自定义世界书 (.json)',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ],
                    if (activeTag != null || _searchQuery.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      TextButton.icon(
                        onPressed: () {
                          _searchCtrl.clear();
                          setState(() {
                            _selectedTag = null;
                            _searchQuery = '';
                          });
                        },
                        icon: const Icon(Icons.refresh_rounded, size: 16),
                        label: const Text('重置筛选条件'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          )
        else
          SliverPadding(
            padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 30),
            sliver: useGrid
                ? SliverLayoutBuilder(
                    builder: (ctx, sliverConstraints) {
                      final w = sliverConstraints.crossAxisExtent;
                      // 桌面超宽屏 (>=1320px) 3 列高定精装书卡，常规桌面/平板 2 列舒展展示，彻底告别扁长卡片空洞
                      final cols = isDesktop
                          ? (w >= 1320 ? 3 : 2)
                          : (w >= 1060 ? 3 : 2);
                      return SliverGrid(
                        key: const Key('worldbook_multi_grid'),
                        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: cols,
                          mainAxisSpacing: isDesktop ? 16 : 14,
                          crossAxisSpacing: isDesktop ? 16 : 14,
                          mainAxisExtent: isDesktop ? 186 : 178,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, index) {
                            final book = books[index];
                            final isOwned =
                                libState.isDownloaded(userId, book.id);
                            return _WorldbookCardItem(
                              book: book,
                              isOwned: isOwned,
                              isDesktop: isDesktop,
                              blur: prefs.glassBlur,
                              onTapDetail: () => _showBookDetailSheet(
                                context,
                                book,
                                userId,
                                isOwned,
                              ),
                              onDownload: () => handleDownload(book),
                              onDiagnose: () => _openBookDiagnostics(
                                context,
                                book,
                                userId,
                              ),
                              onEdit: () => _openBookEditor(
                                context,
                                book,
                                userId,
                              ),
                              onDelete: isOwned
                                  ? () => _confirmAndRemoveBook(
                                        context,
                                        book,
                                        userId,
                                      )
                                  : null,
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
                        isDesktop: false,
                        blur: prefs.glassBlur,
                        onTapDetail: () =>
                            _showBookDetailSheet(context, book, userId, isOwned),
                        onDownload: () => handleDownload(book),
                        onDiagnose: () => _openBookDiagnostics(
                          context,
                          book,
                          userId,
                        ),
                        onEdit: () => _openBookEditor(
                          context,
                          book,
                          userId,
                        ),
                        onDelete: isOwned
                            ? () => _confirmAndRemoveBook(
                                  context,
                                  book,
                                  userId,
                                )
                            : null,
                      );
                    },
                  ),
          ),
      ],
    );
  }
}

/// 桌面端一体化世界书库指挥控制台（与大厅筛选控制台视觉同宗：分段滑轨 + 收拢搜索胶囊 + 排序/计数 + 轻琉璃主题标签带）
class _DesktopWorldbookConsole extends StatelessWidget {
  const _DesktopWorldbookConsole({
    required this.tokens,
    required this.sectionLabel,
    required this.ownedCount,
    required this.totalMatched,
    required this.onlyOwned,
    required this.onSelectOwned,
    required this.searchController,
    required this.searchQuery,
    required this.onSearchChanged,
    required this.onClearSearch,
    required this.sortMode,
    required this.onCycleSort,
    required this.topTags,
    required this.selectedTag,
    required this.onSelectTag,
    required this.onImportWorldbook,
  });

  final TavernThemeTokens tokens;
  final String sectionLabel;
  final int ownedCount;
  final int totalMatched;
  final bool onlyOwned;
  final ValueChanged<bool> onSelectOwned;
  final TextEditingController searchController;
  final String searchQuery;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onClearSearch;
  final _WorldbookSortMode sortMode;
  final VoidCallback onCycleSort;
  final List<MapEntry<String, int>> topTags;
  final String? selectedTag;
  final ValueChanged<String?> onSelectTag;
  final VoidCallback onImportWorldbook;

  @override
  Widget build(BuildContext context) {
    final isDark = tokens.isDark;
    final sortLabel = switch (sortMode) {
      _WorldbookSortMode.recommended => '馆藏精选',
      _WorldbookSortMode.popular => '热门领取',
      _WorldbookSortMode.mostEntries => '词条最多',
    };

    return Container(
      key: const Key('desktop_worldbook_console'),
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
      decoration: BoxDecoration(
        color: isDark
            ? tokens.surfaceElevated.withOpacityCompat(0.76)
            : Colors.white.withOpacityCompat(0.76),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: isDark
              ? Colors.white.withOpacityCompat(0.11)
              : tokens.glassBorder.withOpacityCompat(0.72),
          width: 0.9,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(isDark ? 0.22 : 0.045),
            blurRadius: 18,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 第一行：左侧一体化分段轨 + 右侧收拢搜索胶囊、排序按钮、书卷计数与醒目「导入世界书」按钮
          LayoutBuilder(
            builder: (ctx, box) {
              final searchWidth = box.maxWidth >= 1120
                  ? 260.0
                  : (box.maxWidth >= 920 ? 196.0 : 156.0);
              final filterBar = Container(
                key: const Key('worldbook_filter_bar'),
                height: 36,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: isDark
                      ? Colors.white.withOpacityCompat(0.06)
                      : tokens.accent.withOpacityCompat(0.07),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: tokens.glassBorder.withOpacityCompat(0.45),
                    width: 0.75,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _ConsoleSegmentTab(
                      label: sectionLabel,
                      icon: Icons.auto_stories_rounded,
                      selected: !onlyOwned,
                      tokens: tokens,
                      onTap: () => onSelectOwned(false),
                    ),
                    const SizedBox(width: 2),
                    _ConsoleSegmentTab(
                      label: '账号已领 ($ownedCount)',
                      icon: Icons.inventory_2_outlined,
                      selected: onlyOwned,
                      tokens: tokens,
                      onTap: () => onSelectOwned(true),
                    ),
                  ],
                ),
              );
              final searchPill = SizedBox(
                height: 36,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    color: isDark
                        ? Colors.black.withOpacityCompat(0.28)
                        : Colors.white.withOpacityCompat(0.86),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: searchQuery.isNotEmpty
                          ? tokens.accent.withOpacityCompat(0.55)
                          : tokens.glassBorder.withOpacityCompat(0.65),
                      width: 0.85,
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.search_rounded,
                        size: 16.5,
                        color: searchQuery.isNotEmpty
                            ? tokens.accent
                            : tokens.secondaryText,
                      ),
                      const SizedBox(width: 7),
                      Expanded(
                        child: TextField(
                          controller: searchController,
                          onChanged: onSearchChanged,
                          style: TextStyle(
                            fontSize: 13.0,
                            color: tokens.primaryText,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                            hintText: '搜索书名、角色或设定词…',
                            hintStyle: TextStyle(
                              fontSize: 12.6,
                              color: tokens.secondaryText
                                  .withOpacityCompat(0.75),
                            ),
                            border: InputBorder.none,
                          ),
                        ),
                      ),
                      if (searchQuery.isNotEmpty)
                        Tooltip(
                          message: '清空搜索',
                          child: MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: onClearSearch,
                              child: Padding(
                                padding: const EdgeInsets.all(2),
                                child: Icon(
                                  Icons.cancel_rounded,
                                  size: 15.5,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              );
              final sortPill = Material(
                color: isDark
                    ? Colors.white.withOpacityCompat(0.06)
                    : Colors.white.withOpacityCompat(0.72),
                shape: StadiumBorder(
                  side: BorderSide(
                    color: tokens.glassBorder.withOpacityCompat(0.6),
                    width: 0.8,
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  key: const Key('worldbook_sort_btn'),
                  onTap: onCycleSort,
                  child: SizedBox(
                    height: 36,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.sort_rounded,
                            size: 15,
                            color: tokens.accent,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            sortLabel,
                            style: TextStyle(
                              fontSize: 12.4,
                              fontWeight: FontWeight.w600,
                              color: tokens.primaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
              final importBtn = Tooltip(
                message: '导入自定义世界书（支持 SillyTavern JSON / 粘贴导入）',
                child: FilledButton.icon(
                  key: const Key('worldbook_import_btn'),
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent,
                    foregroundColor: Colors.white,
                    minimumSize: const Size(0, 36),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 0,
                    ),
                    shape: const StadiumBorder(),
                    elevation: 1.5,
                  ),
                  onPressed: onImportWorldbook,
                  icon: const Icon(Icons.upload_file_rounded, size: 16),
                  label: const Text(
                    '导入世界书',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              );

              if (box.maxWidth < 700) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: filterBar,
                          ),
                        ),
                        const SizedBox(width: 8),
                        importBtn,
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(child: searchPill),
                        const SizedBox(width: 8),
                        sortPill,
                      ],
                    ),
                  ],
                );
              }

              return Row(
                children: [
                  filterBar,
                  const SizedBox(width: 10),
                  if (box.maxWidth >= 880) const Spacer(),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: searchWidth),
                      child: searchPill,
                    ),
                  ),
                  const SizedBox(width: 8),
                  sortPill,
                  if (box.maxWidth >= 980) ...[
                    const SizedBox(width: 8),
                    Container(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 11),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: tokens.accent.withOpacityCompat(
                          isDark ? 0.14 : 0.09,
                        ),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '共 $totalMatched 卷',
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w600,
                          color: tokens.accent,
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 8),
                  importBtn,
                ],
              );
            },
          ),

          // 第二行：极淡渐隐分隔丝 + 精选主题标签快速筛选带
          if (topTags.isNotEmpty) ...[
            const SizedBox(height: 9),
            Container(
              height: 0.8,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    Colors.transparent,
                    tokens.glassBorder.withOpacityCompat(0.65),
                    tokens.glassBorder.withOpacityCompat(0.65),
                    Colors.transparent,
                  ],
                  stops: const [0.0, 0.12, 0.88, 1.0],
                ),
              ),
            ),
            const SizedBox(height: 8),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              child: Row(
                children: [
                  _ConsoleTagChip(
                    label: '全部题材',
                    selected: selectedTag == null,
                    tokens: tokens,
                    onTap: () => onSelectTag(null),
                  ),
                  for (final entry in topTags) ...[
                    const SizedBox(width: 6),
                    _ConsoleTagChip(
                      label: entry.key,
                      count: entry.value,
                      selected: selectedTag == entry.key,
                      tokens: tokens,
                      onTap: () => onSelectTag(
                        selectedTag == entry.key ? null : entry.key,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _ConsoleSegmentTab extends StatelessWidget {
  const _ConsoleSegmentTab({
    required this.label,
    required this.icon,
    required this.selected,
    required this.tokens,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final TavernThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 170),
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 13),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: selected ? tokens.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: tokens.accent.withOpacityCompat(0.28),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 14,
                color: selected ? Colors.white : tokens.secondaryText,
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  fontSize: 12.6,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                  color: selected ? Colors.white : tokens.primaryText,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ConsoleTagChip extends StatelessWidget {
  const _ConsoleTagChip({
    required this.label,
    required this.selected,
    required this.tokens,
    required this.onTap,
    this.count,
  });

  final String label;
  final int? count;
  final bool selected;
  final TavernThemeTokens tokens;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final isDark = tokens.isDark;
    return Material(
      color: selected
          ? tokens.accent.withOpacityCompat(isDark ? 0.24 : 0.14)
          : (isDark
              ? Colors.white.withOpacityCompat(0.05)
              : Colors.white.withOpacityCompat(0.62)),
      shape: StadiumBorder(
        side: BorderSide(
          color: selected
              ? tokens.accent.withOpacityCompat(0.62)
              : tokens.glassBorder.withOpacityCompat(0.55),
          width: 0.75,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 4.5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '# $label',
                style: TextStyle(
                  fontSize: 12.2,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: selected ? tokens.accent : tokens.primaryText,
                ),
              ),
              if (count != null && count! > 1) ...[
                const SizedBox(width: 4),
                Text(
                  '$count',
                  style: TextStyle(
                    fontSize: 11.4,
                    fontWeight: FontWeight.w600,
                    color: selected
                        ? tokens.accent.withOpacityCompat(0.85)
                        : tokens.secondaryText.withOpacityCompat(0.75),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _WorldbookCardItem extends StatefulWidget {
  const _WorldbookCardItem({
    required this.book,
    required this.isOwned,
    required this.isDesktop,
    required this.blur,
    required this.onTapDetail,
    required this.onDownload,
    this.onDiagnose,
    this.onEdit,
    this.onDelete,
  });

  final WorldbookPackageModel book;
  final bool isOwned;
  final bool isDesktop;
  final double blur;
  final VoidCallback onTapDetail;
  final VoidCallback onDownload;
  final VoidCallback? onDiagnose;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  @override
  State<_WorldbookCardItem> createState() => _WorldbookCardItemState();
}

class _WorldbookCardItemState extends State<_WorldbookCardItem> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final book = widget.book;
    final isOwned = widget.isOwned;
    final isDesktop = widget.isDesktop;
    final isDynamicCover =
        PortraitMediaTypeExt.inferFromUrl(book.coverAsset).isDynamic;

    final cardBg = tokens.isDark
        ? tokens.surfaceElevated.withOpacityCompat(_hovered ? 0.90 : 0.80)
        : Colors.white.withOpacityCompat(_hovered ? 0.94 : 0.86);

    final borderColor = _hovered
        ? book.accentColor.withOpacityCompat(0.65)
        : (isOwned
            ? book.accentColor.withOpacityCompat(0.36)
            : tokens.glassBorder.withOpacityCompat(0.75));

    final coverWidth = isDesktop ? 108.0 : 86.0;
    final cardContent = AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      decoration: BoxDecoration(
        color: cardBg,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: borderColor,
          width: _hovered ? 1.15 : 0.9,
        ),
        boxShadow: [
          BoxShadow(
            color: _hovered
                ? book.accentColor.withOpacityCompat(
                    tokens.isDark ? 0.24 : 0.14,
                  )
                : Colors.black.withOpacityCompat(
                    tokens.isDark ? 0.24 : 0.055,
                  ),
            blurRadius: _hovered ? 22 : 14,
            offset: Offset(0, _hovered ? 8 : 5),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: widget.onTapDetail,
          child: Padding(
            padding: EdgeInsets.all(isDesktop ? 13 : 12),
            child: Row(
              crossAxisAlignment: isDesktop
                  ? CrossAxisAlignment.stretch
                  : CrossAxisAlignment.start,
              children: [
                // 左侧精装立绘书封（桌面端纵向撑满整卡彻底消除底部死白）
                ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: SizedBox(
                    width: coverWidth,
                    height: isDesktop ? null : 124,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        AnimatedScale(
                          scale: _hovered ? 1.045 : 1.0,
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                          child: TavernPortraitImage(
                            source: book.coverAsset,
                            maxDecodeWidth: 320,
                            alignment: const Alignment(0, -0.35),
                          ),
                        ),
                        // 精装书脊微妙折痕光感
                        Positioned(
                          left: 0,
                          top: 0,
                          bottom: 0,
                          width: 8,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  colors: [
                                    Colors.black.withOpacityCompat(0.24),
                                    Colors.white.withOpacityCompat(0.18),
                                    Colors.transparent,
                                  ],
                                  stops: const [0.0, 0.35, 1.0],
                                ),
                              ),
                            ),
                          ),
                        ),
                        // 底部柔和暗幕承托词条胶囊
                        Positioned(
                          left: 0,
                          right: 0,
                          bottom: 0,
                          height: 44,
                          child: IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    Colors.transparent,
                                    Colors.black.withOpacityCompat(0.68),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                        if (isDynamicCover)
                          Positioned(
                            top: 6,
                            right: 6,
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: isDesktop ? 7 : 6,
                                vertical: isDesktop ? 2.5 : 2,
                              ),
                              decoration: BoxDecoration(
                                color: book.accentColor.withOpacityCompat(0.92),
                                borderRadius: BorderRadius.circular(999),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withOpacityCompat(0.22),
                                    blurRadius: 4,
                                  ),
                                ],
                              ),
                              child: Text(
                                '动态',
                                style: TextStyle(
                                  fontSize: isDesktop ? 10.8 : 9.8,
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        Positioned(
                          left: 6,
                          bottom: 6,
                          child: Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: isDesktop ? 7.5 : 6,
                              vertical: isDesktop ? 2.8 : 2,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacityCompat(0.58),
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(
                                color: Colors.white.withOpacityCompat(0.18),
                                width: 0.6,
                              ),
                            ),
                            child: Text(
                              '${book.effectiveEntriesCount} 词条',
                              style: TextStyle(
                                fontSize: isDesktop ? 11.4 : 10.4,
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
                SizedBox(width: isDesktop ? 14 : 12),

                // 右侧结构化书志内容（桌面端 Spacer 贴底锚定，信息层级饱满优雅）
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize:
                        isDesktop ? MainAxisSize.max : MainAxisSize.min,
                    children: [
                      // 书名标题
                      Text(
                        book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isDesktop ? 15.8 : 15.0,
                          fontWeight: FontWeight.w700,
                          height: 1.25,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 5),
                      // 简介说明
                      Text(
                        book.summary,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: isDesktop ? 12.8 : 12.2,
                          height: 1.46,
                          color: tokens.secondaryText,
                        ),
                      ),
                      const SizedBox(height: 9),
                      // 题材标签组
                      Wrap(
                        spacing: 6,
                        runSpacing: 5,
                        children: book.tags.take(3).map((t) {
                          return Container(
                            padding: EdgeInsets.symmetric(
                              horizontal: isDesktop ? 8.5 : 7,
                              vertical: isDesktop ? 3 : 2.2,
                            ),
                            decoration: BoxDecoration(
                              color: book.accentColor.withOpacityCompat(
                                tokens.isDark ? 0.18 : 0.11,
                              ),
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(
                                color: book.accentColor.withOpacityCompat(0.22),
                                width: 0.6,
                              ),
                            ),
                            child: Text(
                              t,
                              style: TextStyle(
                                fontSize: isDesktop ? 11.8 : 11.0,
                                fontWeight: FontWeight.w600,
                                color: book.accentColor,
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                      if (isDesktop)
                        const Spacer()
                      else
                        const SizedBox(height: 10),
                      // 底部极柔分隔线 + 旅人计数与主按钮
                      Container(
                        padding: EdgeInsets.only(top: isDesktop ? 8 : 2),
                        decoration: isDesktop
                            ? BoxDecoration(
                                border: Border(
                                  top: BorderSide(
                                    color: tokens.glassBorder
                                        .withOpacityCompat(0.42),
                                    width: 0.7,
                                  ),
                                ),
                              )
                            : null,
                        child: Row(
                          children: [
                            Icon(
                              Icons.auto_awesome_outlined,
                              size: isDesktop ? 14.5 : 13.5,
                              color: tokens.secondaryText
                                  .withOpacityCompat(0.85),
                            ),
                            const SizedBox(width: 4),
                            Expanded(
                              child: Text(
                                '${book.downloadsCount} 旅人已领',
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: isDesktop ? 12.4 : 11.6,
                                  fontWeight: FontWeight.w500,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ),
                            if (isDesktop && widget.onDiagnose != null) ...[
                              const SizedBox(width: 6),
                              Tooltip(
                                message: '检测世界书词条与触发规则',
                                child: Material(
                                  color: book.accentColor.withOpacityCompat(
                                    tokens.isDark ? 0.14 : 0.09,
                                  ),
                                  shape: CircleBorder(
                                    side: BorderSide(
                                      color: book.accentColor
                                          .withOpacityCompat(0.34),
                                      width: 0.85,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    key: Key('worldbook_card_diagnose_${book.id}'),
                                    onTap: widget.onDiagnose,
                                    child: SizedBox(
                                      width: 33,
                                      height: 33,
                                      child: Icon(
                                        Icons.health_and_safety_outlined,
                                        size: 16.5,
                                        color: book.accentColor,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            if (isDesktop &&
                                widget.onEdit != null &&
                                (isOwned || book.effectiveCanEdit)) ...[
                              const SizedBox(width: 6),
                              Tooltip(
                                message: book.effectiveCanEdit
                                    ? '编辑此世界书词条'
                                    : '克隆并编辑此世界书',
                                child: Material(
                                  color: tokens.primaryText.withOpacityCompat(
                                    tokens.isDark ? 0.10 : 0.06,
                                  ),
                                  shape: CircleBorder(
                                    side: BorderSide(
                                      color: tokens.glassBorder
                                          .withOpacityCompat(0.75),
                                      width: 0.85,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    key: Key('worldbook_card_edit_${book.id}'),
                                    onTap: widget.onEdit,
                                    child: SizedBox(
                                      width: 33,
                                      height: 33,
                                      child: Icon(
                                        Icons.edit_outlined,
                                        size: 16.0,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            if (isOwned && widget.onDelete != null) ...[
                              const SizedBox(width: 6),
                              Tooltip(
                                message: book.isPrivate
                                    ? '删除此私有世界书'
                                    : '从账号书库移出',
                                child: Material(
                                  color: Colors.redAccent
                                      .withOpacityCompat(tokens.isDark ? 0.14 : 0.09),
                                  shape: CircleBorder(
                                    side: BorderSide(
                                      color: Colors.redAccent
                                          .withOpacityCompat(0.34),
                                      width: 0.85,
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  child: InkWell(
                                    key: Key('worldbook_card_delete_${book.id}'),
                                    onTap: widget.onDelete,
                                    child: SizedBox(
                                      width: isDesktop ? 33 : 30,
                                      height: isDesktop ? 33 : 30,
                                      child: Icon(
                                        Icons.delete_outline_rounded,
                                        size: isDesktop ? 16.5 : 15.5,
                                        color: Colors.redAccent,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(width: 6),
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                minHeight: isDesktop ? 33 : 30,
                              ),
                              child: FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: isOwned
                                      ? tokens.primaryText
                                          .withOpacityCompat(0.09)
                                      : book.accentColor,
                                  foregroundColor: isOwned
                                      ? tokens.secondaryText
                                      : Colors.white,
                                  elevation: 0,
                                  padding: EdgeInsets.symmetric(
                                    horizontal: isDesktop ? 13 : 10,
                                    vertical: isDesktop ? 6 : 4,
                                  ),
                                  minimumSize:
                                      Size(0, isDesktop ? 33 : 30),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                ),
                                onPressed: isOwned
                                    ? widget.onTapDetail
                                    : widget.onDownload,
                                child: Text(
                                  isOwned ? '✓ 已入库' : '免费下载',
                                  maxLines: 1,
                                  softWrap: false,
                                  style: TextStyle(
                                    fontSize: isDesktop ? 12.6 : 12.0,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return RepaintBoundary(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: isDesktop ? (_) => setState(() => _hovered = true) : null,
        onExit: isDesktop ? (_) => setState(() => _hovered = false) : null,
        child: TavernPressScale(
          pressedScale: 0.985,
          child: cardContent,
        ),
      ),
    );
  }
}

/// 世界书库顶部醒目自定义导入快捷横幅（全端可见，零遮挡，兼容 SillyTavern 世界书 JSON 与纯文本粘贴）
class _WorldbookImportCalloutBanner extends StatelessWidget {
  const _WorldbookImportCalloutBanner({
    required this.tokens,
    required this.isDesktop,
    required this.onImport,
  });

  final TavernThemeTokens tokens;
  final bool isDesktop;
  final VoidCallback onImport;

  @override
  Widget build(BuildContext context) {
    final isDark = tokens.isDark;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        key: const Key('worldbook_import_banner'),
        onTap: onImport,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: isDesktop ? 16 : 13,
            vertical: isDesktop ? 12 : 10,
          ),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [
                tokens.accent.withOpacityCompat(isDark ? 0.22 : 0.14),
                tokens.secondaryAccent.withOpacityCompat(isDark ? 0.14 : 0.08),
              ],
            ),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: tokens.accent.withOpacityCompat(isDark ? 0.46 : 0.34),
              width: 1.0,
            ),
          ),
          child: Row(
            children: [
              Container(
                width: isDesktop ? 40 : 36,
                height: isDesktop ? 40 : 36,
                decoration: BoxDecoration(
                  color: tokens.accent.withOpacityCompat(isDark ? 0.28 : 0.18),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.library_add_rounded,
                  size: isDesktop ? 21 : 19,
                  color: tokens.accent,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      '自定义导入世界书',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: isDesktop ? 14.5 : 13.6,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '支持 SillyTavern 世界书 .json 上传或粘贴，导入后可在任意角色聊天中直接绑定启用',
                      maxLines: isDesktop ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: isDesktop ? 12.2 : 11.4,
                        height: 1.35,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                key: const Key('worldbook_banner_import_btn'),
                style: FilledButton.styleFrom(
                  backgroundColor: tokens.accent,
                  foregroundColor: Colors.white,
                  visualDensity: VisualDensity.compact,
                  minimumSize: Size(0, isDesktop ? 36 : 34),
                  padding: EdgeInsets.symmetric(
                    horizontal: isDesktop ? 14 : 11,
                    vertical: 0,
                  ),
                  shape: const StadiumBorder(),
                ),
                onPressed: onImport,
                icon: const Icon(Icons.upload_file_rounded, size: 15),
                label: Text(
                  isDesktop ? '立即导入 JSON' : '立即导入',
                  style: const TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w700,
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
