import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/desktop_cinema_fx.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/domain/portrait_media.dart';
import '../../characters/presentation/widgets/portrait_import_sheet.dart';

/// 自定义背景生效范围
enum CustomBackgroundScope {
  home, // 首页背景
  drawerBanner, // 左侧个人中心头图
  globalChat, // 全部聊天室默认背景
  characterChat, // 仅当前角色聊天室背景
  groupChat, // 仅当前群聊背景
}

/// 打开「自定义背景」底部配置弹窗
/// 支持：从相册/本地上传静态或动态（WebP / GIF / MP4 / WebM）、导入真 Live2D（.zip / .moc3）、
/// 粘贴直链、挑选内置动态/高清壁纸、实时调节遮罩浓度、一键恢复默认
Future<void> showCustomBackgroundSheet(
  BuildContext context, {
  String? characterId,
  String? characterName,
  String? groupId,
  String? groupName,
  CustomBackgroundScope? initialScope,
}) {
  final defaultScope = initialScope ??
      (groupId != null
          ? CustomBackgroundScope.groupChat
          : characterId != null
              ? CustomBackgroundScope.characterChat
              : CustomBackgroundScope.home);
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _CustomBackgroundSheet(
      characterId: characterId,
      characterName: characterName,
      groupId: groupId,
      groupName: groupName,
      initialScope: defaultScope,
    ),
  );
}

class _CustomBackgroundSheet extends ConsumerStatefulWidget {
  const _CustomBackgroundSheet({
    required this.initialScope,
    this.characterId,
    this.characterName,
    this.groupId,
    this.groupName,
  });

  final CustomBackgroundScope initialScope;
  final String? characterId;
  final String? characterName;
  final String? groupId;
  final String? groupName;

  @override
  ConsumerState<_CustomBackgroundSheet> createState() =>
      _CustomBackgroundSheetState();
}

class _CustomBackgroundSheetState
    extends ConsumerState<_CustomBackgroundSheet> {
  late CustomBackgroundScope _scope;
  final TextEditingController _urlCtrl = TextEditingController();
  bool _uploading = false;

  @override
  void initState() {
    super.initState();
    _scope = widget.initialScope;
    _syncUrlField();
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    super.dispose();
  }

  String? _currentUrlForScope(UiPreferences prefs) {
    return switch (_scope) {
      CustomBackgroundScope.home => prefs.customHomeBackgroundUrl,
      CustomBackgroundScope.drawerBanner => prefs.customDrawerBannerUrl,
      CustomBackgroundScope.globalChat => prefs.customChatBackgroundUrl,
      CustomBackgroundScope.characterChat => widget.characterId != null
          ? prefs.chatBackgroundByCharacter[widget.characterId!]
          : null,
      CustomBackgroundScope.groupChat => widget.groupId != null
          ? prefs.groupBackgroundById[widget.groupId!]
          : null,
    };
  }

  Map<String, dynamic>? _currentMetaForScope(UiPreferences prefs) {
    return switch (_scope) {
      CustomBackgroundScope.home => prefs.backgroundMetaByKey['home'],
      CustomBackgroundScope.drawerBanner => prefs.backgroundMetaByKey['drawer'],
      CustomBackgroundScope.globalChat => prefs.backgroundMetaByKey['chat'],
      CustomBackgroundScope.characterChat => widget.characterId != null
          ? prefs.backgroundMetaByKey['char:${widget.characterId!}']
          : null,
      CustomBackgroundScope.groupChat => widget.groupId != null
          ? prefs.backgroundMetaByKey['group:${widget.groupId!}']
          : null,
    };
  }

  void _syncUrlField() {
    final prefs = ref.read(uiPreferencesProvider);
    final cur = _currentUrlForScope(prefs) ?? '';
    // data: URI 太长，不直接塞进输入框，避免影响阅读
    _urlCtrl.text = cur.startsWith('data:') ? '' : cur;
  }

  void _applyUrl(String? url, {Map<String, dynamic>? meta}) {
    final notifier = ref.read(uiPreferencesProvider.notifier);
    switch (_scope) {
      case CustomBackgroundScope.home:
        notifier.setCustomHomeBackground(url, meta: meta);
        break;
      case CustomBackgroundScope.drawerBanner:
        notifier.setCustomDrawerBanner(url, meta: meta);
        break;
      case CustomBackgroundScope.globalChat:
        notifier.setCustomChatBackground(url, meta: meta);
        break;
      case CustomBackgroundScope.characterChat:
        if (widget.characterId != null) {
          notifier.setCharacterChatBackground(
            widget.characterId!,
            url,
            meta: meta,
          );
        }
        break;
      case CustomBackgroundScope.groupChat:
        if (widget.groupId != null) {
          notifier.setGroupChatBackground(
            widget.groupId!,
            url,
            meta: meta,
          );
        }
        break;
    }
    _syncUrlField();
  }

  String _scopeTitle(CustomBackgroundScope scope) {
    return switch (scope) {
      CustomBackgroundScope.home => '首页背景',
      CustomBackgroundScope.drawerBanner => '侧边栏头图',
      CustomBackgroundScope.globalChat => '全部聊天室',
      CustomBackgroundScope.characterChat =>
        widget.characterName != null && widget.characterName!.isNotEmpty
            ? '仅「${widget.characterName}」'
            : '当前聊天室',
      CustomBackgroundScope.groupChat =>
        widget.groupName != null && widget.groupName!.isNotEmpty
            ? '仅「${widget.groupName}」'
            : '当前群聊',
    };
  }

  Future<void> _pickAndUploadImage() async {
    if (_uploading) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const [
          'webp',
          'gif',
          'mp4',
          'webm',
          'png',
          'jpg',
          'jpeg',
        ],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('未能读取所选文件内容，请重试')),
          );
        }
        return;
      }

      setState(() => _uploading = true);
      final rawRes = await TavernApiClient.instance.uploadPortraitMediaBytes(
        bytes,
        filename: file.name,
      );
      final parsed = PortraitImportResult.fromApiJson(rawRes);
      if (!mounted) return;
      final targetUrl = parsed.portraitMeta.resolveMediaUrl(parsed.portraitUrl);
      _applyUrl(targetUrl, meta: parsed.portraitMeta.toJson());
      final label = parsed.portraitType.labelFor(format: parsed.portraitMeta.format);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('已应用$label作为${_scopeTitle(_scope)}')),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('上传动态背景失败：$e')),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _uploading = false);
      }
    }
  }

  Future<void> _importLive2dBackdrop() async {
    if (_uploading) return;
    final currentUrl = _currentUrlForScope(ref.read(uiPreferencesProvider));
    final currentMeta = _currentMetaForScope(ref.read(uiPreferencesProvider));
    final imported = await showPortraitImportSheet(
      context,
      initialUrl: currentUrl,
      initialType: PortraitMediaTypeExt.inferFromUrl(currentUrl),
      initialMeta: PortraitMediaMeta.fromJson(currentMeta),
      initialTab: PortraitImportTab.live2d,
      title: '导入 Live2D 作为${_scopeTitle(_scope)}',
    );
    if (imported == null || !mounted) return;
    final targetUrl =
        imported.portraitMeta.resolveMediaUrl(imported.portraitUrl);
    _applyUrl(targetUrl, meta: imported.portraitMeta.toJson());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('已应用 Live2D 模型作为${_scopeTitle(_scope)}')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);
    final currentUrl = _currentUrlForScope(prefs);
    final currentMetaMap = _currentMetaForScope(prefs);
    final currentMeta = PortraitMediaMeta.fromJson(currentMetaMap);
    final hasCurrent = currentUrl != null && currentUrl.trim().isNotEmpty;
    final currentType = hasCurrent
        ? PortraitMediaTypeExt.inferFromUrl(currentUrl)
        : PortraitMediaType.image;
    final currentBadge = hasCurrent && currentType.isDynamic
        ? currentType.labelFor(
            format: currentMeta.format.isNotEmpty
                ? currentMeta.format
                : PortraitMediaTypeExt.inferFormatFromUrl(currentUrl),
          )
        : null;

    final scopes = <CustomBackgroundScope>[
      if (widget.groupId != null) CustomBackgroundScope.groupChat,
      if (widget.characterId != null) CustomBackgroundScope.characterChat,
      CustomBackgroundScope.home,
      CustomBackgroundScope.drawerBanner,
      CustomBackgroundScope.globalChat,
    ];

    final veilBase = tokens.isDark ? Colors.black : tokens.scaffoldBg;

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.88,
      ),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 顶部拖拽条
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: tokens.secondaryText.withOpacityCompat(0.32),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),

                // 标题栏
                Row(
                  children: [
                    Icon(Icons.wallpaper_rounded,
                        size: 20, color: tokens.accent),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '自定义背景',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    if (prefs.hasAnyCustomBackground)
                      TextButton(
                        onPressed: () {
                          prefsNotifier.clearAllCustomBackgrounds();
                          _syncUrlField();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('已恢复全部默认背景')),
                          );
                        },
                        child: const Text(
                          '全部恢复默认',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 10),

                // 生效范围切换（横向自适应胶囊，窄屏下 3~4 项不挤压截断）
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: scopes.map((s) {
                      final selected = _scope == s;
                      return Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(
                            _scopeTitle(s),
                            maxLines: 1,
                            softWrap: false,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight:
                                  selected ? FontWeight.w700 : FontWeight.w500,
                              color: selected
                                  ? Colors.white
                                  : tokens.primaryText,
                            ),
                          ),
                          selected: selected,
                          showCheckmark: false,
                          selectedColor: tokens.accent,
                          backgroundColor: tokens.surfaceGlass,
                          side: BorderSide(
                            color: selected ? tokens.accent : tokens.glassBorder,
                          ),
                          onSelected: (_) {
                            setState(() => _scope = s);
                            _syncUrlField();
                          },
                        ),
                      );
                    }).toList(),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '均支持循环动态 WebP / GIF / MP4 / WebM 与真 Live2D（.moc3）模型',
                  style: TextStyle(
                    fontSize: 12.2,
                    color: tokens.secondaryText,
                  ),
                ),

                const SizedBox(height: 10),

                // 实时效果预览框
                ClipRRect(
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    height: 148,
                    decoration: BoxDecoration(
                      color: tokens.scaffoldBg,
                      border: Border.all(color: tokens.glassBorder),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        if (hasCurrent)
                          TavernPortraitImage(
                            source: currentUrl,
                            portraitMeta: currentMeta,
                            enableVideo: true,
                            enableLive2d: true,
                            interactive: false,
                            alignment: _scope == CustomBackgroundScope.drawerBanner
                                ? const Alignment(0, -0.45)
                                : Alignment.center,
                            fit: BoxFit.cover,
                          )
                        else
                          Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.image_outlined,
                                  size: 32,
                                  color: tokens.secondaryText
                                      .withOpacityCompat(0.6),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  _scope == CustomBackgroundScope.drawerBanner
                                      ? '当前跟随主题默认头图'
                                      : '当前使用默认背景',
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        if (hasCurrent &&
                            _scope != CustomBackgroundScope.drawerBanner)
                          IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                gradient: LinearGradient(
                                  begin: Alignment.topCenter,
                                  end: Alignment.bottomCenter,
                                  colors: [
                                    veilBase.withOpacityCompat(
                                      (prefs.backdropDim * 0.85)
                                          .clamp(0.15, 0.86),
                                    ),
                                    veilBase.withOpacityCompat(
                                      (prefs.backdropDim + 0.14)
                                          .clamp(0.24, 0.92),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        if (currentBadge != null)
                          Positioned(
                            top: 10,
                            left: 10,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 3.5,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.accent.withOpacityCompat(0.88),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                currentBadge,
                                style: const TextStyle(
                                  fontSize: 11.6,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        if (hasCurrent)
                          Positioned(
                            left: 12,
                            right: 12,
                            bottom: 10,
                            child: Row(
                              children: [
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.surfaceElevated
                                        .withOpacityCompat(0.86),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: tokens.glassBorder,
                                    ),
                                  ),
                                  child: Text(
                                    '实时效果预览 · ${_scopeTitle(_scope)}',
                                    style: TextStyle(
                                      fontSize: 12.6,
                                      fontWeight: FontWeight.w600,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 12),

                // 上传图片 + 恢复默认按钮行
                Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: tokens.accent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 11),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: _uploading ? null : _pickAndUploadImage,
                        icon: _uploading
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Icon(
                                Icons.add_photo_alternate_rounded,
                                size: 18,
                              ),
                        label: Text(
                          _uploading
                              ? '正在上传立绘/背景…'
                              : '选择 WebP / GIF / MP4 / 图片',
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                    if (hasCurrent) ...[
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 11,
                          ),
                          side: BorderSide(color: tokens.glassBorder),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () {
                          _applyUrl(null);
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('已恢复${_scopeTitle(_scope)}为默认'),
                            ),
                          );
                        },
                        icon: const Icon(Icons.restore_rounded, size: 17),
                        label: const Text('恢复默认'),
                      ),
                    ],
                  ],
                ),

                const SizedBox(height: 8),

                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: tokens.accent,
                    side: BorderSide(
                      color: tokens.accent.withOpacityCompat(0.42),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: _uploading ? null : _importLive2dBackdrop,
                  icon: const Icon(Icons.auto_awesome_motion_rounded, size: 18),
                  label: const Text('导入真 Live2D 模型（.zip / .moc3 / .model3.json）'),
                ),

                const SizedBox(height: 12),

                // 粘贴图片 URL
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _urlCtrl,
                        style: TextStyle(
                          fontSize: 13,
                          color: tokens.primaryText,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText:
                              '或粘贴 WebP / GIF / MP4 / .model3.json / 图片链接',
                          hintStyle: TextStyle(
                            fontSize: 12.5,
                            color: tokens.secondaryText,
                          ),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(11),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonal(
                      style: FilledButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(11),
                        ),
                      ),
                      onPressed: () {
                        final raw = _urlCtrl.text.trim();
                        if (raw.isEmpty) {
                          _applyUrl(null);
                          return;
                        }
                        _applyUrl(raw);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('已应用链接作为${_scopeTitle(_scope)}'),
                          ),
                        );
                      },
                      child: const Text('应用'),
                    ),
                  ],
                ),

                const SizedBox(height: 14),

                // 背景遮罩浓度滑块
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '背景遮罩浓度（兼顾画面与文字清晰度）',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: tokens.primaryText,
                      ),
                    ),
                    Text(
                      '${(prefs.backdropDim * 100).round()}%',
                      style: TextStyle(
                        fontSize: 12,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
                Slider(
                  value: prefs.backdropDim,
                  min: 0.15,
                  max: 0.85,
                  activeColor: tokens.accent,
                  onChanged: prefsNotifier.setBackdropDim,
                ),

                const SizedBox(height: 4),

                // 内置 2K 超清二次元场景壁纸快选
                Text(
                  '2K 超清二次元场景壁纸（一键直用）',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(height: 8),
                TavernHorizontalGallery(
                  key: const Key('custom_bg_wallpapers_gallery'),
                  height: 86,
                  separatorWidth: 10,
                  itemCount: TavernPortraitImage.builtInWallpapers.length,
                  itemBuilder: (context, index) {
                      final item = TavernPortraitImage.builtInWallpapers[index];
                      final itemType =
                          PortraitMediaTypeExt.inferFromUrl(item.assetPath);
                      final selected = currentUrl == item.assetPath;
                      return MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: TavernPressScale(
                          pressedScale: 0.96,
                          child: GestureDetector(
                            onTap: () {
                              final builtInMeta =
                                  TavernPortraitImage.buildBuiltInMeta(
                                item.assetPath,
                              );
                              _applyUrl(
                                item.assetPath,
                                meta: builtInMeta.isEmpty
                                    ? null
                                    : builtInMeta.toJson(),
                              );
                            },
                            child: Container(
                              width: 124,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: selected
                                  ? tokens.accent
                                  : tokens.glassBorder,
                              width: selected ? 2 : 1,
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
                                maxDecodeWidth: 512,
                                alignment: Alignment.center,
                              ),
                              Positioned(
                                top: 5,
                                right: 5,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 5.5,
                                    vertical: 1.5,
                                  ),
                                  decoration: BoxDecoration(
                                    gradient: itemType.isDynamic
                                        ? LinearGradient(
                                            colors: [
                                              tokens.accent,
                                              tokens.secondaryAccent,
                                            ],
                                          )
                                        : null,
                                    color: itemType.isDynamic
                                        ? null
                                        : tokens.accent.withOpacityCompat(0.88),
                                    borderRadius: BorderRadius.circular(999),
                                  ),
                                  child: Text(
                                    itemType == PortraitMediaType.video
                                        ? '2K MP4'
                                        : (itemType.isDynamic ? '动态' : '2K'),
                                    style: const TextStyle(
                                      fontSize: 11.0,
                                      fontWeight: FontWeight.w800,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                              ),
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 3,
                                  ),
                                  color: Colors.black.withOpacityCompat(0.55),
                                  child: Text(
                                    item.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontSize: 11.6,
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
                        ),
                      );
                  },
                ),

                const SizedBox(height: 12),

                // 内置动态与角色立绘快选
                Text(
                  '或快速选用内置动态 / 角色立绘',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: tokens.secondaryText,
                  ),
                ),
                const SizedBox(height: 8),
                TavernHorizontalGallery(
                  key: const Key('custom_bg_portraits_gallery'),
                  height: 82,
                  separatorWidth: 10,
                  itemCount: TavernPortraitImage.builtInPortraits.length,
                  itemBuilder: (context, index) {
                      final item = TavernPortraitImage.builtInPortraits[index];
                      final itemType =
                          PortraitMediaTypeExt.inferFromUrl(item.assetPath);
                      final selected = currentUrl == item.assetPath;
                      return MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: TavernPressScale(
                          pressedScale: 0.96,
                          child: GestureDetector(
                            onTap: () {
                              final builtInMeta =
                                  TavernPortraitImage.buildBuiltInMeta(
                                item.assetPath,
                              );
                              _applyUrl(
                                item.assetPath,
                                meta: builtInMeta.isEmpty
                                    ? null
                                    : builtInMeta.toJson(),
                              );
                            },
                            child: Container(
                              width: 112,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: selected
                                  ? tokens.accent
                                  : tokens.glassBorder,
                              width: selected ? 2 : 1,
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
                                maxDecodeWidth: 420,
                                alignment: const Alignment(0, -0.35),
                              ),
                              if (itemType.isDynamic)
                                Positioned(
                                  top: 5,
                                  right: 5,
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 5.5,
                                      vertical: 1.5,
                                    ),
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          tokens.accent,
                                          tokens.secondaryAccent,
                                        ],
                                      ),
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: Text(
                                      itemType == PortraitMediaType.video
                                          ? 'MP4'
                                          : '动态',
                                      style: const TextStyle(
                                        fontSize: 11.0,
                                        fontWeight: FontWeight.w800,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                                ),
                              Positioned(
                                left: 0,
                                right: 0,
                                bottom: 0,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 3,
                                  ),
                                  color: Colors.black.withOpacityCompat(0.55),
                                  child: Text(
                                    item.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      fontSize: 11.6,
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
                        ),
                      );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
