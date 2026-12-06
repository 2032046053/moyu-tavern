import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/tavern_theme.dart';
import '../data/mock_character_repository.dart';
import '../domain/character.dart';

/// 自定义创建酒馆 / 角色工坊界面
/// - 顶部实时渲染毛玻璃立绘海报卡预览
/// - 支持 6 套二次元色盘切换、立绘 URL、快捷宏与动作符号插入、JSON 角色卡一键解析
class CreateTavernScreen extends ConsumerStatefulWidget {
  const CreateTavernScreen({super.key});

  @override
  ConsumerState<CreateTavernScreen> createState() => _CreateTavernScreenState();
}

class _CreateTavernScreenState extends ConsumerState<CreateTavernScreen> {
  final _nameCtrl = TextEditingController();
  final _titleCtrl = TextEditingController();
  final _taglineCtrl = TextEditingController();
  final _locationCtrl = TextEditingController(text: '专属酒馆 · 吧台前');
  final _portraitUrlCtrl = TextEditingController();
  final _personaCtrl = TextEditingController();
  final _openingCtrl = TextEditingController();
  final _customTagCtrl = TextEditingController();

  TavernColorPalette _selectedPalette = TavernColorPalette.presets.first;
  final Set<String> _selectedTags = {'奇幻', '长文RP'};
  bool _enableStatusBar = true;
  double _initialAffinity = 65;

  static const List<String> _presetTags = [
    '奇幻',
    '赛博',
    '日常',
    '古风',
    '悬疑',
    '治愈',
    '慢热',
    '长文RP',
  ];

  @override
  void initState() {
    super.initState();
    for (final ctrl in [
      _nameCtrl,
      _titleCtrl,
      _taglineCtrl,
      _portraitUrlCtrl,
    ]) {
      ctrl.addListener(_onPreviewFieldChanged);
    }
  }

  void _onPreviewFieldChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    for (final ctrl in [
      _nameCtrl,
      _titleCtrl,
      _taglineCtrl,
      _locationCtrl,
      _portraitUrlCtrl,
      _personaCtrl,
      _openingCtrl,
      _customTagCtrl,
    ]) {
      ctrl.dispose();
    }
    super.dispose();
  }

  void _insertInto(
    TextEditingController controller,
    String prefix, [
    String suffix = '',
  ]) {
    final val = controller.value;
    final text = val.text;
    final start = val.selection.isValid ? val.selection.start : text.length;
    final end = val.selection.isValid ? val.selection.end : text.length;
    final selected = text.substring(start, end);

    final nextText =
        '${text.substring(0, start)}$prefix$selected$suffix${text.substring(end)}';
    final nextOffset = start + prefix.length + selected.length;

    controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
  }

  void _showJsonImportDialog() {
    final jsonCtrl = TextEditingController();
    showDialog<void>(
      context: context,
      builder: (dialogCtx) {
        return AlertDialog(
          title: const Text('粘贴角色卡 JSON 导入'),
          content: TextField(
            controller: jsonCtrl,
            minLines: 5,
            maxLines: 10,
            decoration: const InputDecoration(
              hintText: '粘贴标准 Tavern / Character Card V2 JSON 内容…',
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
                final parsed = CharacterListNotifier.tryParseCharacterCardJson(
                  jsonCtrl.text,
                );
                if (parsed == null) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('未能识别有效的角色卡 JSON 格式')),
                  );
                  return;
                }
                setState(() {
                  _nameCtrl.text = parsed.name;
                  _titleCtrl.text = parsed.title;
                  if (parsed.persona.isNotEmpty) {
                    _personaCtrl.text = parsed.persona;
                  }
                  if (parsed.firstMes.isNotEmpty) {
                    _openingCtrl.text = parsed.firstMes;
                  }
                  if (parsed.tags.isNotEmpty) {
                    _selectedTags
                      ..clear()
                      ..addAll(parsed.tags);
                  }
                });
                Navigator.pop(dialogCtx);
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('已导入角色「${parsed.name}」，可继续微调氛围')),
                );
              },
              child: const Text('解析填入'),
            ),
          ],
        );
      },
    );
  }

  void _handleCreate() {
    final name = _nameCtrl.text.trim();
    final title = _titleCtrl.text.trim();
    if (name.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('请先填写酒馆主理人 / 角色名称')),
      );
      return;
    }

    final resolvedTitle = title.isEmpty ? '深夜秘境 · 专属酒馆主理人' : title;
    final resolvedOpening = _openingCtrl.text.trim().isEmpty
        ? '*木门上的风铃轻响，灯火映出温暖的轮廓。$name抬起头看向刚进门的你，微微一笑。*\n\n'
            '「欢迎来到我的酒馆，{{user}}。今晚想喝点什么，还是直接聊聊你的故事？」'
        : _openingCtrl.text.trim();

    final resolvedTagline = _taglineCtrl.text.trim().isEmpty
        ? resolvedOpening.replaceAll('\n', ' ')
        : _taglineCtrl.text.trim();

    final cleanUrl = _portraitUrlCtrl.text.trim();
    final newId = 'custom_${DateTime.now().millisecondsSinceEpoch}';

    final newCard = CharacterCardModel(
      id: newId,
      name: name,
      title: resolvedTitle,
      tagline: resolvedTagline,
      tags: _selectedTags.isEmpty ? const ['自建'] : _selectedTags.toList(),
      openingMessage: resolvedOpening,
      themeColors: _selectedPalette.gradientColors,
      accentColor: _selectedPalette.accentColor,
      lorebookCount: _enableStatusBar ? 2 : 1,
      lastMessagePreview: resolvedTagline,
      lastActiveLabel: '刚刚创建',
      systemPersona: _personaCtrl.text.trim(),
      initialLocation: _locationCtrl.text.trim().isEmpty
          ? '专属酒馆 · 吧台前'
          : _locationCtrl.text.trim(),
      initialAffinity: _initialAffinity.round(),
      enableStatusBar: _enableStatusBar,
      isCustom: true,
      portraitAssetOrUrl: cleanUrl.isEmpty ? null : cleanUrl,
    );

    ref.read(characterListProvider.notifier).addCustomTavern(newCard);
    context.pushReplacement('/chat/$newId');
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);

    final previewName =
        _nameCtrl.text.trim().isEmpty ? '未命名角色' : _nameCtrl.text.trim();
    final previewTitle = _titleCtrl.text.trim().isEmpty
        ? '星夜秘境 · 专属酒馆主理人'
        : _titleCtrl.text.trim();
    final previewTagline = _taglineCtrl.text.trim().isEmpty
        ? '「在这里写下推开酒馆木门时的第一抹印象……」'
        : _taglineCtrl.text.trim();
    final previewUrl = _portraitUrlCtrl.text.trim();

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (tokens.usePortraitBackdrop)
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0.65, -0.75),
                  radius: 1.4,
                  colors: [
                    _selectedPalette.accentColor.withOpacityCompat(0.24),
                    tokens.scaffoldBg,
                  ],
                ),
              ),
            ),

          SafeArea(
            child: Column(
              children: [
                // 顶栏
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 6, 12, 6),
                  child: Row(
                    children: [
                      IconButton(
                        icon: Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 18,
                          color: tokens.primaryText,
                        ),
                        onPressed: () => context.pop(),
                      ),
                      Expanded(
                        child: Text(
                          '创建专属酒馆',
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _showJsonImportDialog,
                        icon: Icon(
                          Icons.file_upload_outlined,
                          size: 17,
                          color: _selectedPalette.accentColor,
                        ),
                        label: Text(
                          '导入 JSON',
                          style: TextStyle(
                            fontSize: 13,
                            color: _selectedPalette.accentColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                // 可滚动表单主体
                Expanded(
                  child: ListView(
                    physics: const BouncingScrollPhysics(),
                    padding: const EdgeInsets.fromLTRB(18, 6, 18, 24),
                    children: [
                      // 1. 实时海报卡预览
                      _LivePosterPreview(
                        name: previewName,
                        title: previewTitle,
                        tagline: previewTagline,
                        palette: _selectedPalette,
                        portraitUrl: previewUrl,
                        blur: prefs.glassBlur,
                      ),
                      const SizedBox(height: 18),

                      // 2. 基础名片信息组
                      _FormSectionCard(
                        title: '一、 酒馆与主理人名片',
                        blur: prefs.glassBlur,
                        children: [
                          _LabeledInput(
                            label: '角色 / 酒馆主理人姓名 *',
                            hint: '例如：艾莉娅、白川 零',
                            controller: _nameCtrl,
                          ),
                          const SizedBox(height: 12),
                          _LabeledInput(
                            label: '酒馆场景与头衔',
                            hint: '例如：迷雾港湾 · 占卜酒馆老板娘',
                            controller: _titleCtrl,
                          ),
                          const SizedBox(height: 12),
                          _LabeledInput(
                            label: '首页卡片氛围引言',
                            hint: '展示在书架海报底部的一句话台词…',
                            controller: _taglineCtrl,
                            maxLines: 2,
                          ),
                          const SizedBox(height: 12),
                          _LabeledInput(
                            label: '初始所在场景地点',
                            hint: '例如：二楼露台 · 壁炉旁',
                            controller: _locationCtrl,
                          ),
                          const SizedBox(height: 14),
                          Text(
                            '题材与风格标签',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 7,
                            runSpacing: 7,
                            children: [
                              ...{..._presetTags, ..._selectedTags}.map((tag) {
                                final selected = _selectedTags.contains(tag);
                                return FilterChip(
                                  label: Text(tag),
                                  selected: selected,
                                  selectedColor: _selectedPalette.accentColor
                                      .withOpacityCompat(0.28),
                                  checkmarkColor: tokens.primaryText,
                                  labelStyle: TextStyle(
                                    fontSize: 12,
                                    color: selected
                                        ? tokens.primaryText
                                        : tokens.secondaryText,
                                  ),
                                  onSelected: (val) {
                                    setState(() {
                                      if (val) {
                                        _selectedTags.add(tag);
                                      } else {
                                        _selectedTags.remove(tag);
                                      }
                                    });
                                  },
                                );
                              }),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: _customTagCtrl,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: tokens.primaryText,
                                  ),
                                  decoration: InputDecoration(
                                    isDense: true,
                                    hintText: '输入自定义标签…',
                                    hintStyle: TextStyle(
                                      fontSize: 12.5,
                                      color: tokens.secondaryText,
                                    ),
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 9,
                                    ),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(10),
                                      borderSide:
                                          BorderSide(color: tokens.glassBorder),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              OutlinedButton(
                                onPressed: () {
                                  final t = _customTagCtrl.text.trim();
                                  if (t.isNotEmpty) {
                                    setState(() {
                                      _selectedTags.add(t);
                                      _customTagCtrl.clear();
                                    });
                                  }
                                },
                                child: const Text('添加'),
                              ),
                            ],
                          ),
                        ],
                      ),

                      const SizedBox(height: 16),

                      // 3. 立绘与二次元氛围色盘组
                      _FormSectionCard(
                        title: '二、 立绘底衬与氛围色盘',
                        blur: prefs.glassBlur,
                        children: [
                          Text(
                            '选择专属主题光晕色盘',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: TavernColorPalette.presets.map((palette) {
                              final isSelected =
                                  palette.id == _selectedPalette.id;
                              return GestureDetector(
                                onTap: () => setState(
                                  () => _selectedPalette = palette,
                                ),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 180),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 7,
                                  ),
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(
                                      colors: palette.gradientColors,
                                    ),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(
                                      color: isSelected
                                          ? palette.accentColor
                                          : Colors.white.withOpacityCompat(0.16),
                                      width: isSelected ? 1.6 : 0.9,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Container(
                                        width: 11,
                                        height: 11,
                                        decoration: BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: palette.accentColor,
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Text(
                                        palette.name,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          color: Colors.white,
                                          fontWeight: FontWeight.w500,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                          const SizedBox(height: 14),
                          _LabeledInput(
                            label: '角色立绘图片直链 URL（选填）',
                            hint: 'https://... 留空则自动生成星尘光晕立绘底衬',
                            controller: _portraitUrlCtrl,
                          ),
                        ],
                      ),

                      const SizedBox(height: 16),

                      // 4. 灵魂设定与首句开场白组
                      _FormSectionCard(
                        title: '三、 角色灵魂设定与开场白',
                        blur: prefs.glassBlur,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '角色性格与酒馆背景设定',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ),
                              _MiniInsertButton(
                                label: '+ {{char}}',
                                onTap: () =>
                                    _insertInto(_personaCtrl, '{{char}}'),
                              ),
                              const SizedBox(width: 6),
                              _MiniInsertButton(
                                label: '+ {{user}}',
                                onTap: () =>
                                    _insertInto(_personaCtrl, '{{user}}'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 7),
                          _RawMultilineField(
                            controller: _personaCtrl,
                            hint: '描述 {{char}} 的身世、说话语气、与 {{user}} 的关系，以及这家酒馆的独特规则…',
                            minLines: 3,
                            maxLines: 6,
                          ),
                          const SizedBox(height: 14),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  '推门首句开场白',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ),
                              _MiniInsertButton(
                                label: '*动作*',
                                onTap: () =>
                                    _insertInto(_openingCtrl, '*', '*'),
                              ),
                              const SizedBox(width: 6),
                              _MiniInsertButton(
                                label: '「对话」',
                                onTap: () =>
                                    _insertInto(_openingCtrl, '「', '」'),
                              ),
                              const SizedBox(width: 6),
                              _MiniInsertButton(
                                label: '{{user}}',
                                onTap: () =>
                                    _insertInto(_openingCtrl, '{{user}}'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 7),
                          _RawMultilineField(
                            controller: _openingCtrl,
                            hint: '*风铃轻响，她抬眸望向你…*\n「欢迎光临，{{user}}。」（留空将自动生成默认开场白）',
                            minLines: 4,
                            maxLines: 8,
                          ),
                          const SizedBox(height: 12),
                          SwitchListTile.adaptive(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            activeThumbColor: _selectedPalette.accentColor,
                            title: Text(
                              '开启原生好感度 / 场景状态栏卡片',
                              style: TextStyle(
                                fontSize: 13.5,
                                color: tokens.primaryText,
                              ),
                            ),
                            subtitle: Text(
                              '在每轮回复底部展示时间、地点、心境与好感度进度条',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: tokens.secondaryText,
                              ),
                            ),
                            value: _enableStatusBar,
                            onChanged: (v) =>
                                setState(() => _enableStatusBar = v),
                          ),
                          if (_enableStatusBar) ...[
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  '初始好感度',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                                Text(
                                  '${_initialAffinity.round()} / 100',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                    color: _selectedPalette.accentColor,
                                  ),
                                ),
                              ],
                            ),
                            Slider(
                              value: _initialAffinity,
                              min: 0,
                              max: 100,
                              activeColor: _selectedPalette.accentColor,
                              onChanged: (v) =>
                                  setState(() => _initialAffinity = v),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),

                // 底部确认创建栏
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 6, 18, 12),
                  child: SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: _selectedPalette.accentColor,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      onPressed: _handleCreate,
                      icon: const Icon(Icons.auto_awesome_rounded, size: 19),
                      label: const Text(
                        '点亮招牌并进入酒馆',
                        style: TextStyle(
                          fontSize: 15.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.4,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LivePosterPreview extends StatelessWidget {
  const _LivePosterPreview({
    required this.name,
    required this.title,
    required this.tagline,
    required this.palette,
    required this.portraitUrl,
    required this.blur,
  });

  final String name;
  final String title;
  final String tagline;
  final TavernColorPalette palette;
  final String portraitUrl;
  final double blur;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 186,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: palette.gradientColors,
        ),
        border: Border.all(
          color: palette.accentColor.withOpacityCompat(0.45),
          width: 1.1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (portraitUrl.startsWith('http'))
            Image.network(
              portraitUrl,
              fit: BoxFit.cover,
              alignment: const Alignment(0, -0.25),
              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
            ),
          Positioned(
            right: -12,
            top: -16,
            child: Container(
              width: 145,
              height: 145,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    palette.accentColor.withOpacityCompat(0.38),
                    Colors.transparent,
                  ],
                ),
              ),
              alignment: Alignment.center,
              child: Text(
                name.characters.first,
                style: TextStyle(
                  fontSize: 70,
                  fontWeight: FontWeight.w200,
                  color: Colors.white.withOpacityCompat(0.2),
                ),
              ),
            ),
          ),
          Positioned(
            top: 12,
            left: 14,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: Colors.black.withOpacityCompat(0.38),
                borderRadius: BorderRadius.circular(999),
              ),
              child: Text(
                '实时海报预览',
                style: TextStyle(
                  fontSize: 11,
                  color: palette.accentColor,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
          Positioned(
            left: 12,
            right: 12,
            bottom: 12,
            child: GlassSurface(
              blur: blur,
              color: Colors.black.withOpacityCompat(0.45),
              borderColor: Colors.white.withOpacityCompat(0.2),
              borderRadius: BorderRadius.circular(16),
              padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        name,
                        style: const TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12,
                            color: palette.accentColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    tagline,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.white.withOpacityCompat(0.85),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _FormSectionCard extends StatelessWidget {
  const _FormSectionCard({
    required this.title,
    required this.blur,
    required this.children,
  });

  final String title;
  final double blur;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return GlassSurface(
      blur: blur,
      borderRadius: BorderRadius.circular(20),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: tokens.primaryText,
            ),
          ),
          const SizedBox(height: 13),
          ...children,
        ],
      ),
    );
  }
}

class _LabeledInput extends StatelessWidget {
  const _LabeledInput({
    required this.label,
    required this.hint,
    required this.controller,
    this.maxLines = 1,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            color: tokens.secondaryText,
          ),
        ),
        const SizedBox(height: 6),
        _RawMultilineField(
          controller: controller,
          hint: hint,
          minLines: 1,
          maxLines: maxLines,
        ),
      ],
    );
  }
}

class _RawMultilineField extends StatelessWidget {
  const _RawMultilineField({
    required this.controller,
    required this.hint,
    required this.minLines,
    required this.maxLines,
  });

  final TextEditingController controller;
  final String hint;
  final int minLines;
  final int maxLines;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return TextField(
      controller: controller,
      minLines: minLines,
      maxLines: maxLines,
      style: TextStyle(fontSize: 14, color: tokens.primaryText, height: 1.45),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: TextStyle(
          fontSize: 13,
          color: tokens.secondaryText.withOpacityCompat(0.7),
        ),
        filled: true,
        fillColor: Colors.black.withOpacityCompat(tokens.isDark ? 0.22 : 0.04),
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

class _MiniInsertButton extends StatelessWidget {
  const _MiniInsertButton({
    required this.label,
    required this.onTap,
  });

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: tokens.accent.withOpacityCompat(0.16),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: tokens.accent.withOpacityCompat(0.35)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: tokens.primaryText,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
    );
  }
}
