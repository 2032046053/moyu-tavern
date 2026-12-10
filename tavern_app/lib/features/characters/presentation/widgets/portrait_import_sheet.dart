import 'dart:typed_data';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../../shared/widgets/tavern_portrait_image.dart';
import '../../domain/portrait_media.dart';

/// 立绘导入弹窗默认页签
enum PortraitImportTab {
  media, // 静态 / 循环动态 WebP / GIF / MP4
  live2d, // 真 Live2D Cubism（.zip / .moc3 / .model3.json）
}

/// 打开「动态立绘 / Live2D 导入与调节」弹窗
Future<PortraitImportResult?> showPortraitImportSheet(
  BuildContext context, {
  String? initialUrl,
  PortraitMediaType initialType = PortraitMediaType.image,
  PortraitMediaMeta initialMeta = PortraitMediaMeta.empty,
  PortraitImportTab? initialTab,
  String title = '导入动态立绘 / Live2D 模型',
}) {
  final tab = initialTab ??
      (initialType == PortraitMediaType.live2d
          ? PortraitImportTab.live2d
          : PortraitImportTab.media);
  return showModalBottomSheet<PortraitImportResult>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => _PortraitImportSheet(
      title: title,
      initialUrl: initialUrl ?? '',
      initialType: initialType,
      initialMeta: initialMeta,
      initialTab: tab,
    ),
  );
}

class _PortraitImportSheet extends StatefulWidget {
  const _PortraitImportSheet({
    required this.title,
    required this.initialUrl,
    required this.initialType,
    required this.initialMeta,
    required this.initialTab,
  });

  final String title;
  final String initialUrl;
  final PortraitMediaType initialType;
  final PortraitMediaMeta initialMeta;
  final PortraitImportTab initialTab;

  @override
  State<_PortraitImportSheet> createState() => _PortraitImportSheetState();
}

class _PortraitImportSheetState extends State<_PortraitImportSheet> {
  late PortraitImportTab _activeTab;
  late PortraitMediaType _portraitType;
  late String _portraitUrl;
  late PortraitMediaMeta _portraitMeta;

  final TextEditingController _mediaUrlCtrl = TextEditingController();
  final TextEditingController _live2dUrlCtrl = TextEditingController();
  final TavernLive2dController _live2dCtrl = TavernLive2dController();

  bool _busy = false;
  String? _statusMessage;
  bool _statusIsError = false;

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab;
    _portraitType = widget.initialType;
    _portraitUrl = widget.initialUrl.trim();
    _portraitMeta = widget.initialMeta;

    if (_portraitType == PortraitMediaType.live2d) {
      _live2dUrlCtrl.text = _portraitMeta.modelJsonUrl.isNotEmpty
          ? _portraitMeta.modelJsonUrl
          : _portraitUrl;
    } else if (!_portraitUrl.startsWith('data:')) {
      _mediaUrlCtrl.text = _portraitUrl;
    }

    _live2dCtrl.addListener(_onLive2dStatusChanged);
  }

  void _onLive2dStatusChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _live2dCtrl.removeListener(_onLive2dStatusChanged);
    _live2dCtrl.dispose();
    _mediaUrlCtrl.dispose();
    _live2dUrlCtrl.dispose();
    super.dispose();
  }

  void _setStatus(String? message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _statusMessage = message;
      _statusIsError = isError;
    });
  }

  Future<void> _pickDynamicMediaFile() async {
    if (_busy) return;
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
        _setStatus('未能读取所选文件内容，请重试', isError: true);
        return;
      }

      setState(() => _busy = true);
      _setStatus('正在上传并解析立绘媒体…');
      final rawRes = await TavernApiClient.instance.uploadPortraitMediaBytes(
        bytes,
        filename: file.name.isEmpty ? 'portrait.webp' : file.name,
      );
      final parsed = PortraitImportResult.fromApiJson(rawRes);
      if (!mounted) return;
      setState(() {
        final keepWide = _portraitMeta.wideMediaUrl;
        final keepWidePoster = _portraitMeta.widePosterUrl;
        _portraitType = parsed.portraitType;
        _portraitUrl = parsed.portraitUrl;
        _portraitMeta = parsed.portraitMeta.copyWith(
          wideMediaUrl: parsed.portraitMeta.wideMediaUrl.isNotEmpty
              ? parsed.portraitMeta.wideMediaUrl
              : keepWide,
          widePosterUrl: parsed.portraitMeta.widePosterUrl.isNotEmpty
              ? parsed.portraitMeta.widePosterUrl
              : keepWidePoster,
        );
        if (!parsed.portraitUrl.startsWith('data:')) {
          _mediaUrlCtrl.text = parsed.portraitUrl;
        }
      });
      final label = parsed.portraitType.labelFor(format: parsed.portraitMeta.format);
      _setStatus('已导入$label，可在上方直接预览效果');
    } catch (e) {
      _setStatus('导入立绘失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 上传并绑定配对的桌面端 16:9 横版大背景立绘（支持 MP4 / WebM / 动态 WebP / GIF / 高清图）
  Future<void> _pickWideBackdropMediaFile() async {
    if (_busy) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const [
          'mp4',
          'webm',
          'webp',
          'gif',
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
        _setStatus('未能读取所选横版大背景文件，请重试', isError: true);
        return;
      }

      setState(() => _busy = true);
      _setStatus('正在上传桌面端 16:9 横版大背景立绘…');
      final rawRes = await TavernApiClient.instance.uploadPortraitMediaBytes(
        bytes,
        filename: file.name.isEmpty ? 'wide_backdrop.mp4' : file.name,
      );
      final parsed = PortraitImportResult.fromApiJson(rawRes);
      if (!mounted) return;
      final wideUrl = parsed.portraitMeta.mediaUrl.isNotEmpty
          ? parsed.portraitMeta.mediaUrl
          : parsed.portraitUrl;
      final widePoster = parsed.portraitMeta.posterUrl;
      setState(() {
        _portraitMeta = _portraitMeta.copyWith(
          wideMediaUrl: wideUrl,
          widePosterUrl: widePoster,
        );
      });
      final label = parsed.portraitType.labelFor(format: parsed.portraitMeta.format);
      _setStatus('已绑定桌面端 16:9 横版大背景（$label）：左侧正常显示竖版，桌面大背景自动切换横版');
    } catch (e) {
      _setStatus('上传横版大背景失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _pickPosterImage() async {
    if (_busy) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) return;

      setState(() => _busy = true);
      _setStatus('正在上传静态封面 / 头像图…');
      final uploadedUrl = await TavernApiClient.instance.uploadImageBytes(
        bytes,
        filename: file.name.isEmpty ? 'poster.png' : file.name,
      );
      if (!mounted) return;
      setState(() {
        _portraitMeta = _portraitMeta.copyWith(posterUrl: uploadedUrl);
        if (_portraitType == PortraitMediaType.live2d) {
          _portraitUrl = uploadedUrl;
        }
      });
      _setStatus('已绑定静态封面图（用于圆形头像与加载占位）');
    } catch (e) {
      _setStatus('封面图上传失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _applyMediaUrl() {
    final raw = _mediaUrlCtrl.text.trim();
    if (raw.isEmpty) {
      _setStatus('请先输入立绘媒体直链（支持 WebP / GIF / MP4 / PNG / JPG）', isError: true);
      return;
    }
    final inferred = PortraitMediaTypeExt.inferFromUrl(raw);
    if (inferred == PortraitMediaType.live2d) {
      _live2dUrlCtrl.text = raw;
      setState(() => _activeTab = PortraitImportTab.live2d);
      _applyLive2dUrl();
      return;
    }
    final fmt = PortraitMediaTypeExt.inferFormatFromUrl(raw);
    final keepPoster = raw == _portraitUrl ? _portraitMeta.posterUrl : '';
    final pairedWide = inferPairedWideMediaUrl(raw) ?? _portraitMeta.wideMediaUrl;
    final pairedWidePoster =
        inferPairedWidePosterUrl(raw) ?? _portraitMeta.widePosterUrl;
    setState(() {
      _portraitType = inferred;
      _portraitUrl = raw;
      _portraitMeta = PortraitMediaMeta(
        mediaUrl: raw,
        posterUrl: keepPoster,
        wideMediaUrl: pairedWide,
        widePosterUrl: pairedWidePoster,
        format: fmt,
        loop: inferred != PortraitMediaType.image,
        muted: true,
      );
    });
    _setStatus('已应用${inferred.labelFor(format: fmt)}直链');
  }

  Future<void> _pickLive2dZip() async {
    if (_busy) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['zip'],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) {
        _setStatus('未能读取所选 .zip 压缩包', isError: true);
        return;
      }
      await _uploadLive2dFilePairs([(filename: file.name, bytes: bytes)]);
    } catch (e) {
      _setStatus('读取 Live2D 压缩包失败：$e', isError: true);
    }
  }

  Future<void> _pickLive2dLooseFiles() async {
    if (_busy) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowMultiple: true,
        allowedExtensions: const [
          'moc3',
          'json',
          'png',
          'jpg',
          'jpeg',
          'webp',
          'zip',
        ],
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final pairs = <({String filename, Uint8List bytes})>[];
      for (final f in result.files) {
        final data = f.bytes;
        if (data != null && data.isNotEmpty) {
          pairs.add((filename: f.name, bytes: data));
        }
      }
      if (pairs.isEmpty) {
        _setStatus('未能读取所选文件，请重试', isError: true);
        return;
      }
      await _uploadLive2dFilePairs(pairs);
    } catch (e) {
      _setStatus('读取 Live2D 文件失败：$e', isError: true);
    }
  }

  Future<void> _uploadLive2dFilePairs(
    List<({String filename, Uint8List bytes})> pairs,
  ) async {
    setState(() => _busy = true);
    _setStatus('正在上传并校验 .moc3 模型包…');
    try {
      final rawRes = await TavernApiClient.instance.uploadLive2dFiles(pairs);
      final parsed = PortraitImportResult.fromApiJson(rawRes);
      if (!mounted) return;
      setState(() {
        _portraitType = PortraitMediaType.live2d;
        _portraitUrl = parsed.portraitUrl;
        _portraitMeta = parsed.portraitMeta;
        _live2dUrlCtrl.text = parsed.portraitMeta.modelJsonUrl;
      });
      final ver = parsed.portraitMeta.moc3VersionLabel.isNotEmpty
          ? '（${parsed.portraitMeta.moc3VersionLabel}）'
          : '';
      _setStatus('Live2D 模型校验通过$ver，已加载到上方舞台');
    } catch (e) {
      _setStatus('Live2D 导入失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _applyLive2dUrl() async {
    if (_busy) return;
    final raw = _live2dUrlCtrl.text.trim();
    if (raw.isEmpty) {
      _setStatus('请填写 .model3.json 模型直链地址', isError: true);
      return;
    }
    setState(() => _busy = true);
    _setStatus('正在校验 Live2D 模型地址…');
    try {
      if (TavernApiClient.instance.hasToken) {
        final res = await TavernApiClient.instance.validateLive2dModelUrl(
          raw,
          posterUrl: _portraitMeta.posterUrl,
          scale: _portraitMeta.scale,
          offsetX: _portraitMeta.offsetX,
          offsetY: _portraitMeta.offsetY,
          interactive: _portraitMeta.interactive,
        );
        final parsed = PortraitImportResult.fromApiJson(res);
        if (!mounted) return;
        setState(() {
          _portraitType = PortraitMediaType.live2d;
          _portraitUrl = parsed.portraitUrl;
          _portraitMeta = parsed.portraitMeta;
        });
      } else {
        setState(() {
          _portraitType = PortraitMediaType.live2d;
          _portraitUrl = _portraitMeta.posterUrl.isNotEmpty
              ? _portraitMeta.posterUrl
              : raw;
          _portraitMeta = _portraitMeta.copyWith(
            mediaUrl: raw,
            modelJsonUrl: raw,
          );
        });
      }
      _setStatus('已接入 Live2D 模型链接');
    } catch (e) {
      _setStatus('模型地址校验失败：$e', isError: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _updateLive2dTransform({
    double? scale,
    double? offsetY,
    bool? interactive,
  }) {
    final next = _portraitMeta.copyWith(
      scale: scale ?? _portraitMeta.scale,
      offsetY: offsetY ?? _portraitMeta.offsetY,
      interactive: interactive ?? _portraitMeta.interactive,
    );
    setState(() => _portraitMeta = next);
    _live2dCtrl.setTransform(
      scale: next.scale,
      offsetX: next.offsetX,
      offsetY: next.offsetY,
    );
    if (interactive != null) {
      _live2dCtrl.setInteractive(interactive);
    }
  }

  void _confirmAndClose() {
    if (_portraitUrl.trim().isEmpty && _portraitMeta.modelJsonUrl.isEmpty) {
      _setStatus('请先导入文件或填写有效的立绘地址', isError: true);
      return;
    }
    Navigator.pop(
      context,
      PortraitImportResult(
        portraitType: _portraitType,
        portraitUrl: _portraitUrl,
        portraitMeta: _portraitMeta,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final badgeLabel = _portraitType.labelFor(
      format: _portraitMeta.format.isNotEmpty
          ? _portraitMeta.format
          : PortraitMediaTypeExt.inferFormatFromUrl(_portraitUrl),
    );
    final allMotions = <String>{
      ..._portraitMeta.motions,
      ..._live2dCtrl.status.discoveredMotions,
    }.toList();
    final allExpressions = <String>{
      ..._portraitMeta.expressions,
      ..._live2dCtrl.status.discoveredExpressions,
    }.toList();

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.90,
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
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: tokens.secondaryText.withOpacityCompat(0.32),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Icon(
                      Icons.auto_awesome_motion_rounded,
                      size: 20,
                      color: tokens.accent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        widget.title,
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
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

                // 实时动态预览窗口
                ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: Container(
                    height: 186,
                    decoration: BoxDecoration(
                      color: tokens.scaffoldBg,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: tokens.glassBorder),
                    ),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        TavernPortraitImage(
                          source: _portraitUrl,
                          portraitType: _portraitType,
                          portraitMeta: _portraitMeta,
                          enableVideo: true,
                          enableLive2d: true,
                          interactive: _portraitMeta.interactive,
                          live2dController: _live2dCtrl,
                          alignment: const Alignment(0, -0.35),
                        ),
                        Positioned(
                          top: 10,
                          left: 10,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withOpacityCompat(0.56),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(
                                color: Colors.white.withOpacityCompat(0.24),
                              ),
                            ),
                            child: Text(
                              badgeLabel,
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                        if (_portraitType == PortraitMediaType.live2d &&
                            _portraitMeta.moc3VersionLabel.isNotEmpty)
                          Positioned(
                            top: 10,
                            right: 10,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 4,
                              ),
                              decoration: BoxDecoration(
                                color: tokens.accent.withOpacityCompat(0.84),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                _portraitMeta.moc3VersionLabel,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 12),

                // 导入类型切换
                SegmentedButton<PortraitImportTab>(
                  segments: const [
                    ButtonSegment(
                      value: PortraitImportTab.media,
                      label: Text('WebP / GIF / MP4'),
                      icon: Icon(Icons.movie_filter_outlined, size: 16),
                    ),
                    ButtonSegment(
                      value: PortraitImportTab.live2d,
                      label: Text('Live2D (.moc3)'),
                      icon: Icon(Icons.animation_rounded, size: 16),
                    ),
                  ],
                  selected: {_activeTab},
                  onSelectionChanged: (set) =>
                      setState(() => _activeTab = set.first),
                ),

                const SizedBox(height: 12),

                if (_activeTab == PortraitImportTab.media) ...[
                  Text(
                    '官方精选立绘图（含动态 MP4 / WebP，一键直用）',
                    style: TextStyle(
                      fontSize: 12.2,
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    key: const Key('sheet_official_portraits_list'),
                    height: 96,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: TavernPortraitImage.builtInPortraits.length,
                      separatorBuilder: (_, __) => const SizedBox(width: 9),
                      itemBuilder: (context, index) {
                        final item =
                            TavernPortraitImage.builtInPortraits[index];
                        final itemType =
                            PortraitMediaTypeExt.inferFromUrl(item.assetPath);
                        final selected = _portraitUrl == item.assetPath;
                        return GestureDetector(
                          onTap: () {
                            final meta = TavernPortraitImage.buildBuiltInMeta(
                              item.assetPath,
                            );
                            final normalizedPortrait =
                                inferPairedPortraitMediaUrl(item.assetPath) ??
                                    item.assetPath;
                            setState(() {
                              _portraitUrl = normalizedPortrait;
                              _portraitType = itemType;
                              _portraitMeta = meta;
                              _mediaUrlCtrl.text =
                                  normalizedPortrait.startsWith('assets/')
                                      ? ''
                                      : normalizedPortrait;
                            });
                            final hasWide = meta.wideMediaUrl.isNotEmpty;
                            _setStatus(
                              hasWide
                                  ? '已启用「${item.label}」双比例联动：左侧/手机显示竖版立绘，桌面端大背景自动切换为 16:9 横版立绘'
                                  : '已选用官方${itemType.isDynamic ? "动态" : ""}立绘「${item.label}」，可在上方实时预览',
                            );
                          },
                          child: Container(
                            width: 76,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(13),
                              border: Border.all(
                                color: selected
                                    ? tokens.accent
                                    : tokens.glassBorder,
                                width: selected ? 2.0 : 1.0,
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
                                  maxDecodeWidth: 300,
                                  alignment: const Alignment(0, -0.35),
                                ),
                                if (itemType.isDynamic)
                                  Positioned(
                                    top: 4,
                                    right: 4,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 5,
                                        vertical: 1.5,
                                      ),
                                      decoration: BoxDecoration(
                                        gradient: LinearGradient(
                                          colors: [
                                            tokens.accent,
                                            tokens.secondaryAccent,
                                          ],
                                        ),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        itemType == PortraitMediaType.video
                                            ? 'MP4'
                                            : '动态',
                                        style: const TextStyle(
                                          fontSize: 8.5,
                                          fontWeight: FontWeight.w800,
                                          color: Colors.white,
                                        ),
                                      ),
                                    ),
                                  ),
                                Align(
                                  alignment: Alignment.bottomCenter,
                                  child: Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 3,
                                      vertical: 3,
                                    ),
                                    color: Colors.black.withOpacityCompat(0.62),
                                    child: Text(
                                      item.label,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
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
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    '或自行导入循环透明 WebP、循环 GIF、静音循环 MP4 / WebM 视频，以及高清 PNG / JPG 静态立绘（视频上限 50MB，动图上限 20MB）。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: tokens.secondaryText,
                    ),
                  ),
                  const SizedBox(height: 10),
                  FilledButton.icon(
                    key: const Key('sheet_pick_dynamic_media_button'),
                    style: FilledButton.styleFrom(
                      backgroundColor: tokens.accent,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 11),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: _busy ? null : _pickDynamicMediaFile,
                    icon: _busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: Colors.white,
                            ),
                          )
                        : const Icon(Icons.upload_file_rounded, size: 18),
                    label: Text(
                      _busy ? '正在上传立绘…' : '选择本地 WebP / GIF / MP4 / 图片',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _mediaUrlCtrl,
                          style: TextStyle(
                            fontSize: 13,
                            color: tokens.primaryText,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '或粘贴 .webp / .gif / .mp4 直链（https://...）',
                            hintStyle: TextStyle(
                              fontSize: 12,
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
                        onPressed: _busy ? null : _applyMediaUrl,
                        child: const Text('应用'),
                      ),
                    ],
                  ),
                  if (_portraitType == PortraitMediaType.video) ...[
                    const SizedBox(height: 10),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickPosterImage,
                      icon: const Icon(Icons.image_outlined, size: 17),
                      label: Text(
                        _portraitMeta.posterUrl.isNotEmpty
                            ? '已设置静态封面 / 头像图（点击更换）'
                            : '为 MP4 立绘补充静态封面 / 头像图（选填）',
                      ),
                    ),
                  ],
                  // 桌面端 16:9 横版大背景成对联动配置卡片（支持自动配对或自定义上传第二份横版立绘）
                  const SizedBox(height: 12),
                  Builder(
                    builder: (context) {
                      final resolvedWide =
                          _portraitMeta.resolveWideMediaSource(_portraitUrl);
                      final hasWide =
                          resolvedWide != null && resolvedWide.isNotEmpty;
                      final wideType = hasWide
                          ? PortraitMediaTypeExt.inferFromUrl(resolvedWide)
                          : PortraitMediaType.image;
                      return Container(
                        key: const Key('sheet_wide_backdrop_pairing_card'),
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: hasWide
                              ? tokens.accent.withOpacityCompat(
                                  tokens.isDark ? 0.14 : 0.08,
                                )
                              : tokens.surfaceGlass,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: hasWide
                                ? tokens.accent.withOpacityCompat(0.45)
                                : tokens.glassBorder,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.panorama_wide_angle_select_rounded,
                                  size: 16,
                                  color: tokens.accent,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    '桌面端 16:9 横版大背景配对（双比例联动）',
                                    style: TextStyle(
                                      fontSize: 12.2,
                                      fontWeight: FontWeight.w800,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ),
                                if (hasWide)
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 2,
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
                                      wideType.isDynamic
                                          ? '已联动 ${wideType.labelFor(format: PortraitMediaTypeExt.inferFormatFromUrl(resolvedWide))}'
                                          : '已联动 16:9 横版',
                                      style: const TextStyle(
                                        fontSize: 9.5,
                                        fontWeight: FontWeight.w800,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 5),
                            Text(
                              hasWide
                                  ? '桌面端左侧将保持正常 9:16 竖版立绘，背后整屏大背景自动无缝切换为下方横版立绘。'
                                  : '可额外上传一张 16:9 横版动态 MP4 / WebP / 高清图：左侧/手机播竖版，桌面大背景自动切横版！',
                              style: TextStyle(
                                fontSize: 11.2,
                                height: 1.38,
                                color: tokens.secondaryText,
                              ),
                            ),
                            const SizedBox(height: 9),
                            Row(
                              children: [
                                if (hasWide) ...[
                                  Container(
                                    width: 78,
                                    height: 44,
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(9),
                                      border: Border.all(
                                        color: tokens.accent
                                            .withOpacityCompat(0.55),
                                      ),
                                    ),
                                    clipBehavior: Clip.antiAlias,
                                    child: TavernPortraitImage(
                                      source: resolvedWide,
                                      portraitMeta: _portraitMeta
                                          .buildWideBackdropMeta(_portraitUrl),
                                      enableVideo: false,
                                      enableAnimation: false,
                                      maxDecodeWidth: 320,
                                      alignment: Alignment.center,
                                    ),
                                  ),
                                  const SizedBox(width: 9),
                                ],
                                Expanded(
                                  child: OutlinedButton.icon(
                                    key: const Key(
                                      'sheet_pick_wide_backdrop_button',
                                    ),
                                    style: OutlinedButton.styleFrom(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 10,
                                        vertical: 9,
                                      ),
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(11),
                                      ),
                                    ),
                                    onPressed: _busy
                                        ? null
                                        : _pickWideBackdropMediaFile,
                                    icon: Icon(
                                      Icons.wallpaper_rounded,
                                      size: 16,
                                      color: tokens.accent,
                                    ),
                                    label: Text(
                                      hasWide
                                          ? '更换 16:9 横版大背景'
                                          : '上传 16:9 横版大背景（选填）',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(
                                        fontSize: 11.8,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                                if (_portraitMeta.hasExplicitWideMedia) ...[
                                  const SizedBox(width: 6),
                                  IconButton(
                                    tooltip: '取消自定义横版大背景绑定',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: _busy
                                        ? null
                                        : () {
                                            setState(() {
                                              _portraitMeta =
                                                  _portraitMeta.copyWith(
                                                wideMediaUrl: '',
                                                widePosterUrl: '',
                                              );
                                            });
                                            _setStatus('已移除自定义横版大背景绑定');
                                          },
                                    icon: Icon(
                                      Icons.link_off_rounded,
                                      size: 17,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ] else ...[
                  Text(
                    '支持导入 Live2D Cubism 3/4/5 导出的 .zip 完整模型包（含 .model3.json、.moc3、贴图与动作），也可直接多选 .moc3 与贴图散文件，或粘贴 .model3.json 直链。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.4,
                      color: tokens.secondaryText,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: FilledButton.icon(
                          key: const Key('sheet_pick_live2d_zip_button'),
                          style: FilledButton.styleFrom(
                            backgroundColor: tokens.accent,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: _busy ? null : _pickLive2dZip,
                          icon: const Icon(Icons.folder_zip_outlined, size: 18),
                          label: const Text(
                            '上传 Live2D (.zip)',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          key: const Key('sheet_pick_live2d_files_button'),
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: _busy ? null : _pickLive2dLooseFiles,
                          icon: const Icon(Icons.file_open_outlined, size: 17),
                          label: const Text('选 .moc3 / 散文件'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          key: const Key('sheet_live2d_url_field'),
                          controller: _live2dUrlCtrl,
                          style: TextStyle(
                            fontSize: 13,
                            color: tokens.primaryText,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '或粘贴 .model3.json 链接（https://...）',
                            hintStyle: TextStyle(
                              fontSize: 12,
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
                        key: const Key('sheet_apply_live2d_url_button'),
                        onPressed: _busy ? null : _applyLive2dUrl,
                        child: const Text('接入'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _pickPosterImage,
                    icon: const Icon(Icons.face_retouching_natural, size: 17),
                    label: Text(
                      _portraitMeta.posterUrl.isNotEmpty
                          ? '已设置静态封面 / 头像图（点击更换）'
                          : '补充静态封面 / 头像图（用于书架与圆形头像，选填）',
                    ),
                  ),

                  if (_portraitType == PortraitMediaType.live2d) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: tokens.surfaceGlass,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: tokens.glassBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '模型信息与舞台调校',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              if (_portraitMeta.moc3VersionLabel.isNotEmpty)
                                _InfoPill(text: _portraitMeta.moc3VersionLabel),
                              _InfoPill(
                                text: '贴图 ${_portraitMeta.textureCount}',
                              ),
                              _InfoPill(
                                text: _portraitMeta.hasPhysics
                                    ? '物理引擎已启用'
                                    : '基础骨骼',
                              ),
                              if (allMotions.isNotEmpty)
                                _InfoPill(text: '动作 ${allMotions.length} 组'),
                              if (allExpressions.isNotEmpty)
                                _InfoPill(text: '表情 ${allExpressions.length} 个'),
                            ],
                          ),
                          for (final warn in _portraitMeta.warnings) ...[
                            const SizedBox(height: 6),
                            Text(
                              '提示：$warn',
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: Colors.orangeAccent,
                              ),
                            ),
                          ],
                          const SizedBox(height: 8),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                '模型缩放',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: tokens.secondaryText,
                                ),
                              ),
                              Text(
                                '${_portraitMeta.scale.toStringAsFixed(2)}x',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            value: _portraitMeta.scale.clamp(0.4, 2.2),
                            min: 0.4,
                            max: 2.2,
                            activeColor: tokens.accent,
                            onChanged: (v) => _updateLive2dTransform(scale: v),
                          ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                '垂直位置偏移',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: tokens.secondaryText,
                                ),
                              ),
                              Text(
                                _portraitMeta.offsetY.toStringAsFixed(2),
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ],
                          ),
                          Slider(
                            value: _portraitMeta.offsetY.clamp(-0.6, 0.6),
                            min: -0.6,
                            max: 0.6,
                            activeColor: tokens.accent,
                            onChanged: (v) =>
                                _updateLive2dTransform(offsetY: v),
                          ),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '启用眼神跟随与点击互动',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ),
                              Switch.adaptive(
                                value: _portraitMeta.interactive,
                                activeTrackColor: tokens.accent,
                                onChanged: (v) =>
                                    _updateLive2dTransform(interactive: v),
                              ),
                            ],
                          ),
                          if (allMotions.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: allMotions.take(6).map((m) {
                                return ActionChip(
                                  label: Text(
                                    '动作: $m',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () =>
                                      _live2dCtrl.triggerMotion(m),
                                );
                              }).toList(),
                            ),
                          ],
                          if (allExpressions.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: allExpressions.take(6).map((exp) {
                                return ActionChip(
                                  label: Text(
                                    '表情: $exp',
                                    style: const TextStyle(fontSize: 11),
                                  ),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () =>
                                      _live2dCtrl.setExpression(exp),
                                );
                              }).toList(),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],

                if (_statusMessage != null && _statusMessage!.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    _statusMessage!,
                    style: TextStyle(
                      fontSize: 12,
                      color: _statusIsError
                          ? Colors.redAccent
                          : tokens.accent,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],

                const SizedBox(height: 14),
                FilledButton.icon(
                  key: const Key('sheet_confirm_portrait_button'),
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: _busy ? null : _confirmAndClose,
                  icon: const Icon(Icons.check_circle_outline_rounded, size: 18),
                  label: const Text(
                    '确认应用立绘',
                    style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _InfoPill extends StatelessWidget {
  const _InfoPill({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: tokens.accent.withOpacityCompat(0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: tokens.accent.withOpacityCompat(0.32)),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: tokens.primaryText,
        ),
      ),
    );
  }
}
