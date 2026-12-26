import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../chat/presentation/widgets/stage_micro_fx.dart';
import 'auth_controller.dart';

/// 旅人个人名片与 {{user}} 人设高定工坊弹窗
/// - 手机端（< 600）：优雅圆角磨砂底部抽屉
/// - 平板/桌面端（>= 600）：高定居中悬浮琉璃名片工坊（无底栏拖拽条、带主题极光封面与实时名片预览）
void showUserProfileSheet(BuildContext context) {
  showTavernAdaptiveModal<void>(
    context: context,
    desktopMaxWidth: 590,
    desktopMaxHeightFactor: 0.88,
    builder: (_) => const _UserProfileSheet(),
  );
}

class _UserProfileSheet extends ConsumerStatefulWidget {
  const _UserProfileSheet();

  @override
  ConsumerState<_UserProfileSheet> createState() => _UserProfileSheetState();
}

class _UserProfileSheetState extends ConsumerState<_UserProfileSheet> {
  static const List<({String label, String snippet})> _personaPresets = [
    (
      label: '温和旅人',
      snippet: '性格温和敏锐的酒馆常客，善于倾听角色心事，习惯在夜色里带上一杯微甜热饮。',
    ),
    (
      label: '毒舌侦探',
      snippet: '观察力极强、言辞略带调侃的神秘来客，总能一眼看穿对方的口是心非。',
    ),
    (
      label: '异界行者',
      snippet: '游历诸界的星穹旅人，随身携带着一枚泛着微光的旧怀表，偏爱浪漫与冒险。',
    ),
  ];

  late final TextEditingController _nicknameCtrl;
  late final TextEditingController _avatarCtrl;
  late final TextEditingController _personaCtrl;
  late final TextEditingController _birthdayCtrl;
  bool _uploadingAvatar = false;
  bool _showAvatarUrlEditor = false;
  bool _avatarHovered = false;

  @override
  void initState() {
    super.initState();
    final user = ref.read(authControllerProvider).user;
    _nicknameCtrl = TextEditingController(text: user?.nickname ?? '');
    final initialAvatar = user?.avatarUrl ?? '';
    _avatarCtrl = TextEditingController(
      text: initialAvatar == TavernPortraitImage.defaultUserAvatar
          ? ''
          : initialAvatar,
    );
    _personaCtrl = TextEditingController(text: user?.userPersona ?? '');
    _birthdayCtrl = TextEditingController();
    _nicknameCtrl.addListener(_onPreviewChanged);
    _avatarCtrl.addListener(_onPreviewChanged);
    _personaCtrl.addListener(_onPreviewChanged);
    _birthdayCtrl.addListener(_onPreviewChanged);
    _loadBirthday();
  }

  Future<void> _loadBirthday() async {
    final saved = await RealtimeEasterEggService.loadSavedBirthday();
    if (mounted && saved.isNotEmpty && _birthdayCtrl.text.isEmpty) {
      setState(() => _birthdayCtrl.text = saved);
    }
  }

  Future<void> _pickBirthday() async {
    final now = DateTime.now();
    DateTime initial = DateTime(now.year, now.month, now.day);
    final raw = _birthdayCtrl.text.trim();
    if (raw.length == 5 && raw[2] == '-') {
      final mm = int.tryParse(raw.substring(0, 2));
      final dd = int.tryParse(raw.substring(3, 5));
      if (mm != null &&
          dd != null &&
          mm >= 1 &&
          mm <= 12 &&
          dd >= 1 &&
          dd <= 31) {
        initial = DateTime(now.year, mm, dd.clamp(1, 28));
      }
    }
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2000, 1, 1),
      lastDate: DateTime(now.year + 1, 12, 31),
      helpText: '选择你的生日（仅保存月-日，生日当天解锁角色慢递与拍立得彩蛋）',
    );
    if (picked != null && mounted) {
      final formatted =
          '${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
      setState(() => _birthdayCtrl.text = formatted);
    }
  }

  void _onPreviewChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _pickAvatarFromGallery() async {
    if (_uploadingAvatar) return;
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null || bytes.isEmpty) return;

      setState(() => _uploadingAvatar = true);
      final uploadedUrl = await TavernApiClient.instance.uploadImageBytes(
        bytes,
        filename: file.name.isEmpty ? 'avatar.jpg' : file.name,
      );
      if (!mounted) return;
      setState(() {
        _avatarCtrl.text = uploadedUrl;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('已上传新头像，点击「保存资料」即可同步生效'),
          duration: Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('上传头像失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _uploadingAvatar = false);
    }
  }

  void _saveProfile() {
    ref.read(authControllerProvider.notifier).updatePersona(
          nickname: _nicknameCtrl.text,
          userPersona: _personaCtrl.text,
          avatarUrl: _avatarCtrl.text,
        );
    final bdayRaw = _birthdayCtrl.text.trim();
    final validBday =
        RegExp(r'^(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$').hasMatch(bdayRaw);
    RealtimeEasterEggService.saveBirthday(validBday ? bdayRaw : '');
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('旅人名片与人设已保存'),
        duration: Duration(seconds: 1),
      ),
    );
  }

  @override
  void dispose() {
    _nicknameCtrl.removeListener(_onPreviewChanged);
    _avatarCtrl.removeListener(_onPreviewChanged);
    _personaCtrl.removeListener(_onPreviewChanged);
    _birthdayCtrl.removeListener(_onPreviewChanged);
    _nicknameCtrl.dispose();
    _avatarCtrl.dispose();
    _personaCtrl.dispose();
    _birthdayCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final user = ref.watch(authControllerProvider).user;
    if (user == null) return const SizedBox.shrink();

    final isDialogMode = isTabletOrDesktopLayout(context);
    final liveNickname = _nicknameCtrl.text.trim().isEmpty
        ? user.nickname
        : _nicknameCtrl.text.trim();
    final liveAvatar = _avatarCtrl.text.trim().isEmpty
        ? user.avatarUrl
        : _avatarCtrl.text.trim();
    final hasCustomAvatar = _avatarCtrl.text.trim().isNotEmpty;
    final livePersona = _personaCtrl.text.trim();
    final liveBirthday = _birthdayCtrl.text.trim();

    final cardContent = GlassSurface(
      key: const Key('profile_studio_card'),
      blur: (prefs.glassBlur + 8).clamp(16.0, 24.0),
      color: tokens.surfaceElevated.withOpacityCompat(
        tokens.isDark ? 0.84 : 0.93,
      ),
      borderColor: tokens.accent.withOpacityCompat(tokens.isDark ? 0.38 : 0.28),
      borderRadius: BorderRadius.circular(isDialogMode ? 26 : 24),
      boxShadow: [
        BoxShadow(
          color: tokens.accent.withOpacityCompat(tokens.isDark ? 0.20 : 0.10),
          blurRadius: 36,
          spreadRadius: 1,
          offset: const Offset(0, 12),
        ),
        BoxShadow(
          color: Colors.black.withOpacityCompat(tokens.isDark ? 0.45 : 0.12),
          blurRadius: 28,
          offset: const Offset(0, 14),
        ),
      ],
      child: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 1. 顶部主题极光流光封面 + 实时旅人名片预览区
              _buildHeroNamecardBanner(
                tokens: tokens,
                prefs: prefs,
                isDialogMode: isDialogMode,
                liveNickname: liveNickname,
                liveAvatar: liveAvatar,
                livePersona: livePersona,
                liveBirthday: liveBirthday,
                email: user.email,
                hasCustomAvatar: hasCustomAvatar,
              ),

              // 2. 表单编辑区（分组微玻璃卡片，层次通透不沉闷）
              Padding(
                padding: EdgeInsets.fromLTRB(
                  isDialogMode ? 22 : 16,
                  16,
                  isDialogMode ? 22 : 16,
                  18,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 头像直链按需展开区（避免冗长 URL 霸占主视觉）
                    AnimatedCrossFade(
                      duration: const Duration(milliseconds: 200),
                      crossFadeState: _showAvatarUrlEditor
                          ? CrossFadeState.showSecond
                          : CrossFadeState.showFirst,
                      firstChild: const SizedBox.shrink(),
                      secondChild: Padding(
                        padding: const EdgeInsets.only(bottom: 14),
                        child: _ProfileSectionCard(
                          tokens: tokens,
                          child: _ProfileInputField(
                            key: const Key('profile_avatar_url_field'),
                            icon: Icons.link_rounded,
                            label: '自定义头像直链 URL（支持静态图 / GIF / WebP）',
                            hint: 'https://... 留空则使用默认二次元旅人头像',
                            controller: _avatarCtrl,
                            trailing: hasCustomAvatar
                                ? IconButton(
                                    tooltip: '清空直链',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () =>
                                        setState(() => _avatarCtrl.clear()),
                                    icon: Icon(
                                      Icons.close_rounded,
                                      size: 16,
                                      color: tokens.secondaryText,
                                    ),
                                  )
                                : null,
                          ),
                        ),
                      ),
                    ),

                    // 基本身份与生日分组（宽屏双栏对齐，窄屏自动堆叠）
                    _ProfileSectionCard(
                      tokens: tokens,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final twoCol = constraints.maxWidth >= 440;
                          final nicknameWidget = _ProfileInputField(
                            key: const Key('profile_nickname_field'),
                            icon: Icons.badge_outlined,
                            label: '旅人署名（对话中 {{user}} 称呼）',
                            hint: '输入你的昵称…',
                            controller: _nicknameCtrl,
                          );
                          final birthdayWidget = _ProfileInputField(
                            key: const Key('profile_birthday_field'),
                            icon: Icons.cake_outlined,
                            label: '旅人生日（MM-DD · 生日专属彩蛋）',
                            hint: '如 08-15（选填）',
                            controller: _birthdayCtrl,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                if (liveBirthday.isNotEmpty)
                                  IconButton(
                                    tooltip: '清除生日',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: () =>
                                        setState(() => _birthdayCtrl.clear()),
                                    icon: Icon(
                                      Icons.close_rounded,
                                      size: 15,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                Padding(
                                  padding: const EdgeInsets.only(right: 4),
                                  child: TextButton.icon(
                                    key: const Key('profile_pick_birthday_btn'),
                                    style: TextButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 8,
                                        vertical: 4,
                                      ),
                                      backgroundColor: tokens.accent
                                          .withOpacityCompat(0.14),
                                      foregroundColor: tokens.accent,
                                      shape: RoundedRectangleBorder(
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                    ),
                                    onPressed: _pickBirthday,
                                    icon: const Icon(
                                      Icons.calendar_month_rounded,
                                      size: 14,
                                    ),
                                    label: const Text(
                                      '选日期',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          );
                          if (twoCol) {
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(flex: 11, child: nicknameWidget),
                                const SizedBox(width: 12),
                                Expanded(flex: 10, child: birthdayWidget),
                              ],
                            );
                          }
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              nicknameWidget,
                              const SizedBox(height: 12),
                              birthdayWidget,
                            ],
                          );
                        },
                      ),
                    ),

                    const SizedBox(height: 12),

                    // 默认玩家人设卡片 + 快捷人设灵感胶囊
                    _ProfileSectionCard(
                      tokens: tokens,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(
                                Icons.auto_stories_outlined,
                                size: 15,
                                color: tokens.accent,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  '默认玩家签名与人设 (User Persona)',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12.4,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ),
                              Text(
                                '${livePersona.length} 字',
                                style: TextStyle(
                                  fontSize: 11,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _personaCtrl,
                            minLines: 2,
                            maxLines: 4,
                            style: TextStyle(
                              fontSize: 13.6,
                              height: 1.5,
                              color: tokens.primaryText,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: '描述你在酒馆故事中的身份、性格或随身信物…',
                              hintStyle: TextStyle(
                                fontSize: 12.8,
                                color:
                                    tokens.secondaryText.withOpacityCompat(0.7),
                              ),
                              filled: true,
                              fillColor: Colors.black.withOpacityCompat(
                                tokens.isDark ? 0.24 : 0.035,
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 11,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(13),
                                borderSide: BorderSide(
                                  color: tokens.glassBorder
                                      .withOpacityCompat(0.8),
                                ),
                              ),
                              enabledBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(13),
                                borderSide: BorderSide(
                                  color: tokens.glassBorder
                                      .withOpacityCompat(0.8),
                                ),
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(13),
                                borderSide: BorderSide(
                                  color: tokens.accent.withOpacityCompat(0.75),
                                  width: 1.3,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 9),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                '灵感模板',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.secondaryText,
                                ),
                              ),
                              for (final p in _personaPresets)
                                ActionChip(
                                  visualDensity: VisualDensity.compact,
                                  materialTapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                  ),
                                  backgroundColor: tokens.accent
                                      .withOpacityCompat(
                                          tokens.isDark ? 0.13 : 0.08),
                                  side: BorderSide(
                                    color:
                                        tokens.accent.withOpacityCompat(0.28),
                                  ),
                                  label: Text(
                                    p.label,
                                    style: TextStyle(
                                      fontSize: 11.2,
                                      fontWeight: FontWeight.w600,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                  onPressed: () {
                                    setState(() {
                                      _personaCtrl.text = p.snippet;
                                    });
                                  },
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),

                    const SizedBox(height: 16),

                    // 3. 精致底栏操作区
                    Row(
                      children: [
                        if (isDialogMode) ...[
                          Icon(
                            Icons.sync_rounded,
                            size: 14,
                            color: tokens.secondaryText,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              '保存后立即同步到对话中的 {{user}}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11.5,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ),
                          const SizedBox(width: 12),
                          OutlinedButton(
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 18,
                                vertical: 11,
                              ),
                              side: BorderSide(color: tokens.glassBorder),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: () => Navigator.pop(context),
                            child: const Text('取消'),
                          ),
                          const SizedBox(width: 10),
                          _GradientPrimaryButton(
                            accent: tokens.accent,
                            secondaryAccent: tokens.secondaryAccent,
                            label: '保存资料',
                            icon: Icons.check_rounded,
                            onPressed: _saveProfile,
                          ),
                        ] else ...[
                          Expanded(
                            child: OutlinedButton(
                              style: OutlinedButton.styleFrom(
                                padding:
                                    const EdgeInsets.symmetric(vertical: 12),
                                side: BorderSide(color: tokens.glassBorder),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(13),
                                ),
                              ),
                              onPressed: () => Navigator.pop(context),
                              child: const Text('取消'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            flex: 2,
                            child: _GradientPrimaryButton(
                              accent: tokens.accent,
                              secondaryAccent: tokens.secondaryAccent,
                              label: '保存资料',
                              icon: Icons.check_rounded,
                              onPressed: _saveProfile,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    if (isDialogMode) {
      return cardContent;
    }

    return Padding(
      padding: EdgeInsets.only(
        left: 12,
        right: 12,
        bottom: MediaQuery.viewInsetsOf(context).bottom + 12,
      ),
      child: SafeArea(
        top: false,
        child: cardContent,
      ),
    );
  }

  Widget _buildHeroNamecardBanner({
    required TavernThemeTokens tokens,
    required UiPreferences prefs,
    required bool isDialogMode,
    required String liveNickname,
    required String liveAvatar,
    required String livePersona,
    required String liveBirthday,
    required String email,
    required bool hasCustomAvatar,
  }) {
    final customBg = prefs.customHomeBackgroundUrl?.trim() ?? '';
    return ClipRRect(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(isDialogMode ? 25 : 23),
      ),
      child: Stack(
        children: [
          // 顶部轻微主题壁纸透光层 + 极光渐变，与大厅背景质感完美融为一体
          Positioned.fill(
            child: Opacity(
              opacity: tokens.isDark ? 0.24 : 0.16,
              child: TavernPortraitImage(
                source: customBg.isNotEmpty
                    ? customBg
                    : prefs.preset.wallpaperAssetFor(isWide: true),
                enableVideo: false,
                maxDecodeWidth: 960,
                alignment: Alignment.topCenter,
                fit: BoxFit.cover,
              ),
            ),
          ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    tokens.accent.withOpacityCompat(tokens.isDark ? 0.34 : 0.20),
                    tokens.secondaryAccent
                        .withOpacityCompat(tokens.isDark ? 0.24 : 0.14),
                    tokens.surfaceElevated
                        .withOpacityCompat(tokens.isDark ? 0.90 : 0.92),
                  ],
                  stops: const [0.0, 0.48, 1.0],
                ),
              ),
            ),
          ),
          // 右上角柔光装饰光斑
          Positioned(
            right: -32,
            top: -36,
            child: IgnorePointer(
              child: Container(
                width: 148,
                height: 148,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      tokens.accent.withOpacityCompat(0.32),
                      Colors.transparent,
                    ],
                  ),
                ),
              ),
            ),
          ),
          Container(
            padding: EdgeInsets.fromLTRB(
              isDialogMode ? 22 : 16,
              isDialogMode ? 18 : 10,
              isDialogMode ? 18 : 14,
              16,
            ),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: tokens.accent.withOpacityCompat(0.22),
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!isDialogMode) ...[
                  Center(
                    child: Container(
                      width: 38,
                      height: 4,
                      margin: const EdgeInsets.only(bottom: 12),
                      decoration: BoxDecoration(
                        color: tokens.secondaryText.withOpacityCompat(0.35),
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                  ),
                ],
                // 顶行标题 + 关闭按钮
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: tokens.accent.withOpacityCompat(0.18),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: tokens.accent.withOpacityCompat(0.38),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.auto_awesome_rounded,
                            size: 12.5,
                            color: tokens.accent,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            '编辑旅人名片',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        email,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.6,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: '关闭',
                      visualDensity: VisualDensity.compact,
                      style: IconButton.styleFrom(
                        backgroundColor: tokens.surfaceGlass.withOpacityCompat(
                          tokens.isDark ? 0.55 : 0.78,
                        ),
                      ),
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: tokens.primaryText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                // 实时名片预览行：发光头像 + 实时署名/生日/人设预览
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Tooltip(
                      message: '点击从本地相册上传新头像（支持静态图与 GIF）',
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        onEnter: (_) => setState(() => _avatarHovered = true),
                        onExit: (_) => setState(() => _avatarHovered = false),
                        child: GestureDetector(
                          onTap: _pickAvatarFromGallery,
                          child: AnimatedScale(
                            scale: _avatarHovered ? 1.04 : 1.0,
                            duration: const Duration(milliseconds: 160),
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Container(
                                  padding: const EdgeInsets.all(3),
                                  decoration: BoxDecoration(
                                    shape: BoxShape.circle,
                                    gradient: LinearGradient(
                                      begin: Alignment.topLeft,
                                      end: Alignment.bottomRight,
                                      colors: [
                                        tokens.accent,
                                        tokens.secondaryAccent,
                                      ],
                                    ),
                                    boxShadow: [
                                      BoxShadow(
                                        color: tokens.accent
                                            .withOpacityCompat(0.36),
                                        blurRadius: 16,
                                        spreadRadius: 1,
                                      ),
                                    ],
                                  ),
                                  child: TavernUserAvatar(
                                    source: liveAvatar,
                                    fallbackText: liveNickname,
                                    accentColor: tokens.accent,
                                    radius: isDialogMode ? 33 : 29,
                                  ),
                                ),
                                Positioned(
                                  right: -2,
                                  bottom: -2,
                                  child: Container(
                                    width: 24,
                                    height: 24,
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        colors: [
                                          tokens.accent,
                                          tokens.secondaryAccent,
                                        ],
                                      ),
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: Colors.white,
                                        width: 1.8,
                                      ),
                                    ),
                                    child: _uploadingAvatar
                                        ? const Padding(
                                            padding: EdgeInsets.all(4.5),
                                            child: CircularProgressIndicator(
                                              strokeWidth: 1.8,
                                              color: Colors.white,
                                            ),
                                          )
                                        : const Icon(
                                            Icons.photo_camera_rounded,
                                            size: 12.5,
                                            color: Colors.white,
                                          ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 15),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                liveNickname,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: isDialogMode ? 19 : 17,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                  letterSpacing: 0.2,
                                ),
                              ),
                              if (liveBirthday.isNotEmpty)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.secondaryAccent
                                        .withOpacityCompat(0.20),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: tokens.secondaryAccent
                                          .withOpacityCompat(0.45),
                                    ),
                                  ),
                                  child: Text(
                                    '🎂 $liveBirthday',
                                    style: TextStyle(
                                      fontSize: 10.8,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            livePersona.isEmpty
                                ? '填写下方签名与人设，让每位酒馆角色记住你的模样'
                                : livePersona,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.1,
                              height: 1.4,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 13),
                // 头像工坊快捷胶囊条
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 7,
                        ),
                        backgroundColor: tokens.accent.withOpacityCompat(0.20),
                        foregroundColor: tokens.primaryText,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999),
                          side: BorderSide(
                            color: tokens.accent.withOpacityCompat(0.42),
                          ),
                        ),
                      ),
                      onPressed:
                          _uploadingAvatar ? null : _pickAvatarFromGallery,
                      icon: _uploadingAvatar
                          ? const SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(
                              Icons.photo_library_outlined,
                              size: 14.5,
                              color: tokens.accent,
                            ),
                      label: Text(
                        _uploadingAvatar ? '上传中…' : '相册选图 / GIF',
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    OutlinedButton.icon(
                      key: const Key('profile_toggle_avatar_url_btn'),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 7,
                        ),
                        foregroundColor: tokens.primaryText,
                        backgroundColor: tokens.surfaceGlass.withOpacityCompat(
                          tokens.isDark ? 0.55 : 0.78,
                        ),
                        side: BorderSide(
                          color: _showAvatarUrlEditor
                              ? tokens.accent.withOpacityCompat(0.55)
                              : tokens.glassBorder,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(999),
                        ),
                      ),
                      onPressed: () => setState(
                        () => _showAvatarUrlEditor = !_showAvatarUrlEditor,
                      ),
                      icon: Icon(
                        _showAvatarUrlEditor
                            ? Icons.expand_less_rounded
                            : Icons.link_rounded,
                        size: 15,
                        color: tokens.accent,
                      ),
                      label: Text(
                        _showAvatarUrlEditor
                            ? '收起直链'
                            : (hasCustomAvatar ? '编辑头像直链' : '使用图片直链'),
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (hasCustomAvatar)
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 7,
                          ),
                          foregroundColor: tokens.secondaryText,
                        ),
                        onPressed: () => setState(() => _avatarCtrl.clear()),
                        icon: const Icon(Icons.restore_rounded, size: 14.5),
                        label: const Text(
                          '恢复默认',
                          style: TextStyle(fontSize: 11.8),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _ProfileSectionCard extends StatelessWidget {
  const _ProfileSectionCard({
    required this.tokens,
    required this.child,
  });

  final TavernThemeTokens tokens;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass.withOpacityCompat(
          tokens.isDark ? 0.44 : 0.72,
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: tokens.glassBorder.withOpacityCompat(0.85),
        ),
      ),
      child: child,
    );
  }
}

class _ProfileInputField extends StatelessWidget {
  const _ProfileInputField({
    super.key,
    required this.icon,
    required this.label,
    required this.hint,
    required this.controller,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final String hint;
  final TextEditingController controller;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 14.5, color: tokens.accent),
            const SizedBox(width: 5),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.2,
                  fontWeight: FontWeight.w700,
                  color: tokens.primaryText,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 7),
        TextField(
          controller: controller,
          style: TextStyle(fontSize: 13.8, color: tokens.primaryText),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            hintStyle: TextStyle(
              fontSize: 12.6,
              color: tokens.secondaryText.withOpacityCompat(0.7),
            ),
            suffixIcon: trailing,
            suffixIconConstraints: const BoxConstraints(minHeight: 34),
            filled: true,
            fillColor: Colors.black.withOpacityCompat(
              tokens.isDark ? 0.24 : 0.035,
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 12,
              vertical: 11,
            ),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(13),
              borderSide: BorderSide(
                color: tokens.glassBorder.withOpacityCompat(0.8),
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(13),
              borderSide: BorderSide(
                color: tokens.glassBorder.withOpacityCompat(0.8),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(13),
              borderSide: BorderSide(
                color: tokens.accent.withOpacityCompat(0.75),
                width: 1.3,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _GradientPrimaryButton extends StatelessWidget {
  const _GradientPrimaryButton({
    required this.accent,
    required this.secondaryAccent,
    required this.label,
    required this.icon,
    required this.onPressed,
  });

  final Color accent;
  final Color secondaryAccent;
  final String label;
  final IconData icon;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [accent, Color.lerp(accent, secondaryAccent, 0.45)!],
        ),
        borderRadius: BorderRadius.circular(13),
        boxShadow: [
          BoxShadow(
            color: accent.withOpacityCompat(0.32),
            blurRadius: 14,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(13),
          onTap: onPressed,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 11),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 16, color: Colors.white),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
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
