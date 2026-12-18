import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/desktop_cinema_fx.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/domain/character.dart';
import '../../characters/domain/portrait_media.dart';
import '../domain/worldbook_package.dart';
import 'worldbook_controller.dart';

/// 馆长 / 创作者向公共「世界书库」添加新角色世界书的发布页面
/// 支持：自定义书封、添加多条世界书词条、导入标准 SillyTavern Lorebook JSON、可选附赠配套角色卡
class PublishWorldbookScreen extends ConsumerStatefulWidget {
  const PublishWorldbookScreen({super.key});

  @override
  ConsumerState<PublishWorldbookScreen> createState() =>
      _PublishWorldbookScreenState();
}

class _PublishWorldbookScreenState
    extends ConsumerState<PublishWorldbookScreen> {
  final _titleCtrl = TextEditingController();
  final _summaryCtrl = TextEditingController();
  final _entryTitleCtrl = TextEditingController();
  final _entryKeysCtrl = TextEditingController();
  final _entryContentCtrl = TextEditingController();
  final _charNameCtrl = TextEditingController();
  final _charTitleCtrl = TextEditingController();
  final _charOpeningCtrl = TextEditingController();

  String _selectedCover = TavernPortraitImage.sakuraBannerAnimated;
  final TavernColorPalette _selectedPalette = TavernColorPalette.presets[1];
  bool _includeCompanionChar = false;
  final List<WorldbookEntryModel> _entries = [
    const WorldbookEntryModel(
      id: 'init_1',
      title: '核心世界观总纲',
      keywords: '常驻激活',
      content: '在此定义角色所处时代、酒馆核心规则与特殊名词设定。',
      isConstant: true,
    ),
  ];

  @override
  void dispose() {
    for (final c in [
      _titleCtrl,
      _summaryCtrl,
      _entryTitleCtrl,
      _entryKeysCtrl,
      _entryContentCtrl,
      _charNameCtrl,
      _charTitleCtrl,
      _charOpeningCtrl,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  void _addEntry() {
    final t = _entryTitleCtrl.text.trim();
    final content = _entryContentCtrl.text.trim();
    if (t.isEmpty || content.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请填写词条标题与设定正文')),
      );
      return;
    }
    setState(() {
      _entries.add(
        WorldbookEntryModel(
          id: 'e_${DateTime.now().millisecondsSinceEpoch}',
          title: t,
          keywords: _entryKeysCtrl.text.trim().isEmpty
              ? '常驻设定'
              : _entryKeysCtrl.text.trim(),
          content: content,
          isConstant: _entryKeysCtrl.text.trim().isEmpty,
        ),
      );
      _entryTitleCtrl.clear();
      _entryKeysCtrl.clear();
      _entryContentCtrl.clear();
    });
  }

  void _showLorebookJsonDialog() {
    final jsonCtrl = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('粘贴酒馆世界书 JSON 导入'),
        content: TextField(
          controller: jsonCtrl,
          minLines: 5,
          maxLines: 10,
          decoration: const InputDecoration(
            hintText: '粘贴包含 "entries" 字段的标准 World Info / Lorebook JSON…',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () {
              final parsed =
                  WorldbookLibraryNotifier.tryParseSillyTavernLorebookJson(
                jsonCtrl.text,
              );
              if (parsed == null) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('未识别到有效的世界书 entries 数据')),
                );
                return;
              }
              setState(() {
                _entries
                  ..clear()
                  ..addAll(parsed);
              });
              Navigator.pop(dialogCtx);
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text('已成功解析导入 ${parsed.length} 条世界书词条')),
              );
            },
            child: const Text('解析导入'),
          ),
        ],
      ),
    );
  }

  Future<void> _handlePublish() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请填写角色世界书名称')),
      );
      return;
    }
    if (_entries.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请至少保留 1 条世界书词条')),
      );
      return;
    }

    final user = ref.read(authControllerProvider).user;
    CharacterCardModel? bundledChar;
    if (_includeCompanionChar && _charNameCtrl.text.trim().isNotEmpty) {
      final cname = _charNameCtrl.text.trim();
      final ctitle = _charTitleCtrl.text.trim().isEmpty
          ? '$title · 配套角色'
          : _charTitleCtrl.text.trim();
      final copen = _charOpeningCtrl.text.trim().isEmpty
          ? '*书页翻动间，光影凝成熟悉的身影。$cname向你伸出手。*\n\n「欢迎步入《$title》的世界，{{user}}。」'
          : _charOpeningCtrl.text.trim();

      bundledChar = CharacterCardModel(
        id: 'wb_char_${DateTime.now().millisecondsSinceEpoch}',
        name: cname,
        title: ctitle,
        tagline: copen.replaceAll('\n', ' '),
        tags: const ['世界书配套', '免费上新'],
        openingMessage: copen,
        themeColors: _selectedPalette.gradientColors,
        accentColor: _selectedPalette.accentColor,
        lorebookCount: _entries.length,
        lastMessagePreview: copen,
        lastActiveLabel: '新书解锁',
        isCustom: true,
        portraitAssetOrUrl: _selectedCover,
      );
    }

    final newBook = WorldbookPackageModel(
      id: 'wb_${DateTime.now().millisecondsSinceEpoch}',
      title: title,
      author: user?.nickname ?? '墨屿馆长',
      summary: _summaryCtrl.text.trim().isEmpty
          ? '馆长最新上传的精选角色世界书，供所有旅人免费下载到账号。'
          : _summaryCtrl.text.trim(),
      coverAsset: _selectedCover,
      accentColor: _selectedPalette.accentColor,
      tags: [
        if (bundledChar != null) '附赠新角色',
        '馆长上新',
        '免费获取',
      ],
      entries: List.unmodifiable(_entries),
      downloadsCount: 1,
      bundledCharacter: bundledChar,
    );

    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(worldbookLibraryProvider.notifier).publishNewWorldbook(
            newBook: newBook,
            creatorUserId: user?.id ?? 'u_guest',
          );
    } catch (error) {
      if (!mounted) return;
      messenger.showSnackBar(
        SnackBar(content: Text('世界书上架失败（未发布）：$error')),
      );
      return;
    }

    if (!mounted) return;
    context.pop();
    messenger.showSnackBar(
      SnackBar(content: Text('《$title》已上架至世界书库，所有用户均可免费下载！')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final isDesktop = isDesktopTavernLayout(context);

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: isDesktop
          ? null
          : AppBar(
              leading: IconButton(
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
                onPressed: () => context.pop(),
              ),
              title: const Text(
                '上架角色世界书',
                style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700),
              ),
              actions: [
                TextButton.icon(
                  onPressed: _showLorebookJsonDialog,
                  icon: Icon(Icons.code_rounded, size: 17, color: tokens.accent),
                  label: Text(
                    '导入 JSON',
                    style: TextStyle(color: tokens.accent, fontSize: 13),
                  ),
                ),
              ],
            ),
      body: DesktopPageStageWrapper(
        maxWidth: 960,
        stageKey: const Key('desktop_publish_worldbook_stage'),
        title: '上架角色世界书',
        subtitle: '定制书封立绘、设定词条与可选附赠角色卡，共享到公共世界书库',
        glyph: TavernVectorGlyph.worldbook,
        actions: [
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: tokens.accent,
              side: BorderSide(color: tokens.accent.withOpacityCompat(0.45)),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(999),
              ),
            ),
            onPressed: _showLorebookJsonDialog,
            icon: const Icon(Icons.code_rounded, size: 16),
            label: const Text(
              '导入 JSON',
              style: TextStyle(fontSize: 12.2, fontWeight: FontWeight.w700),
            ),
          ),
        ],
        child: Column(
        children: [
          Expanded(
            child: ListView(
              physics: const BouncingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(18, 8, 18, 24),
              children: [
                // 1. 基本信息与立绘封面
                GlassSurface(
                  blur: prefs.glassBlur,
                  borderRadius: BorderRadius.circular(20),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '一、 世界书封面与简介',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TavernHorizontalGallery(
                        height: 92,
                        separatorWidth: 10,
                        itemCount:
                            TavernPortraitImage.builtInPortraits.length,
                        itemBuilder: (_, idx) {
                            final item =
                                TavernPortraitImage.builtInPortraits[idx];
                            final selected = _selectedCover == item.assetPath;
                            return MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: TavernPressScale(
                                pressedScale: 0.95,
                                child: GestureDetector(
                                  onTap: () => setState(
                                    () => _selectedCover = item.assetPath,
                                  ),
                                  child: Container(
                                    width: 72,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(12),
                                      border: Border.all(
                                        color: selected
                                            ? tokens.accent
                                            : tokens.glassBorder,
                                        width: selected ? 2.2 : 1,
                                      ),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        TavernPortraitImage(
                                          source: item.assetPath,
                                          enableVideo: false,
                                          enableAnimation: false,
                                          maxDecodeWidth: 280,
                                          fit: BoxFit.cover,
                                          alignment: const Alignment(0, -0.35),
                                        ),
                                        if (PortraitMediaTypeExt.inferFromUrl(
                                                item.assetPath)
                                            .isDynamic)
                                          Positioned(
                                            top: 3,
                                            right: 3,
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(
                                                horizontal: 4.5,
                                                vertical: 1,
                                              ),
                                              decoration: BoxDecoration(
                                                color: tokens.accent
                                                    .withOpacityCompat(0.9),
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                              ),
                                              child: Text(
                                                PortraitMediaTypeExt.inferFromUrl(
                                                          item.assetPath,
                                                        ) ==
                                                        PortraitMediaType.video
                                                    ? 'MP4'
                                                    : '动态',
                                                style: const TextStyle(
                                                  fontSize: 10.5,
                                                  fontWeight: FontWeight.w800,
                                                  color: Colors.white,
                                                ),
                                              ),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            );
                        },
                      ),
                      const SizedBox(height: 12),
                      _SimpleInput(
                        controller: _titleCtrl,
                        hint: '角色世界书标题 *（例如：学园都市奇谭录）',
                      ),
                      const SizedBox(height: 10),
                      _SimpleInput(
                        controller: _summaryCtrl,
                        hint: '世界书亮点简介（展示给下载的旅人）…',
                        maxLines: 3,
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // 2. 世界书词条编辑
                GlassSurface(
                  blur: prefs.glassBlur,
                  borderRadius: BorderRadius.circular(20),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '二、 收录词条列表 (${_entries.length})',
                        style: TextStyle(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 10),
                      ..._entries.map((e) {
                        return Container(
                          margin: const EdgeInsets.only(bottom: 8),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: tokens.primaryText.withOpacityCompat(0.05),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      e.title,
                                      style: TextStyle(
                                        fontSize: 13,
                                        fontWeight: FontWeight.w600,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                    Text(
                                      '关键词：${e.keywords}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.2,
                                        color: tokens.secondaryText,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                icon: const Icon(
                                  Icons.remove_circle_outline,
                                  size: 18,
                                  color: Colors.redAccent,
                                ),
                                onPressed: () =>
                                    setState(() => _entries.remove(e)),
                              ),
                            ],
                          ),
                        );
                      }),
                      const Divider(height: 20),
                      _SimpleInput(
                        controller: _entryTitleCtrl,
                        hint: '新增词条标题（如：隐藏地点规则）',
                      ),
                      const SizedBox(height: 8),
                      _SimpleInput(
                        controller: _entryKeysCtrl,
                        hint: '触发关键词，逗号分隔（留空则为常驻设定）',
                      ),
                      const SizedBox(height: 8),
                      _SimpleInput(
                        controller: _entryContentCtrl,
                        hint: '词条设定正文内容…',
                        maxLines: 3,
                      ),
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: OutlinedButton.icon(
                          onPressed: _addEntry,
                          icon: const Icon(Icons.add_rounded, size: 16),
                          label: const Text('加入词条列表'),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // 3. 可选绑定配套角色
                GlassSurface(
                  blur: prefs.glassBlur,
                  borderRadius: BorderRadius.circular(20),
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        activeThumbColor: tokens.accent,
                        title: Text(
                          '附赠配套新角色酒馆卡',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        subtitle: Text(
                          '开启后，用户下载本世界书时将自动获得该角色',
                          style: TextStyle(
                            fontSize: 12.6,
                            color: tokens.secondaryText,
                          ),
                        ),
                        value: _includeCompanionChar,
                        onChanged: (v) =>
                            setState(() => _includeCompanionChar = v),
                      ),
                      if (_includeCompanionChar) ...[
                        const SizedBox(height: 10),
                        _SimpleInput(
                          controller: _charNameCtrl,
                          hint: '配套角色姓名（如：月见 栞）',
                        ),
                        const SizedBox(height: 8),
                        _SimpleInput(
                          controller: _charTitleCtrl,
                          hint: '角色头衔（如：古籍馆守书人）',
                        ),
                        const SizedBox(height: 8),
                        _SimpleInput(
                          controller: _charOpeningCtrl,
                          hint: '角色首句开场白（选填）…',
                          maxLines: 3,
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),

          // 底部发布按钮
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
              child: SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent,
                    foregroundColor: Colors.white,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(15),
                    ),
                  ),
                  onPressed: _handlePublish,
                  icon: const Icon(Icons.cloud_upload_outlined, size: 19),
                  label: const Text(
                    '上架到世界书库供用户免费下载',
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
      ),
    );
  }
}

class _SimpleInput extends StatelessWidget {
  const _SimpleInput({
    required this.controller,
    required this.hint,
    this.maxLines = 1,
  });

  final TextEditingController controller;
  final String hint;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return TextField(
      controller: controller,
      minLines: 1,
      maxLines: maxLines,
      style: TextStyle(fontSize: 13.8, color: tokens.primaryText),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: TextStyle(
          fontSize: 13,
          color: tokens.secondaryText.withOpacityCompat(0.72),
        ),
        filled: true,
        fillColor: Colors.black.withOpacityCompat(tokens.isDark ? 0.20 : 0.04),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: tokens.glassBorder),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: tokens.glassBorder),
        ),
      ),
    );
  }
}
