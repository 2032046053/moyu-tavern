import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../chat/presentation/widgets/stage_micro_fx.dart';
import 'auth_controller.dart';

/// 旅人个人名片与 {{user}} 人设弹窗面板
void showUserProfileSheet(BuildContext context) {
  showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _UserProfileSheet(),
  );
}

class _UserProfileSheet extends ConsumerStatefulWidget {
  const _UserProfileSheet();

  @override
  ConsumerState<_UserProfileSheet> createState() => _UserProfileSheetState();
}

class _UserProfileSheetState extends ConsumerState<_UserProfileSheet> {
  late final TextEditingController _nicknameCtrl;
  late final TextEditingController _avatarCtrl;
  late final TextEditingController _personaCtrl;
  late final TextEditingController _birthdayCtrl;
  bool _uploadingAvatar = false;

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
    _avatarCtrl.addListener(_onAvatarTextChanged);
    _personaCtrl = TextEditingController(text: user?.userPersona ?? '');
    _birthdayCtrl = TextEditingController();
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
      if (mm != null && dd != null && mm >= 1 && mm <= 12 && dd >= 1 && dd <= 31) {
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

  void _onAvatarTextChanged() {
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
          content: Text('已从相册选取新头像，点击「保存资料」即可生效'),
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

  @override
  void dispose() {
    _avatarCtrl.removeListener(_onAvatarTextChanged);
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

    return Padding(
      padding: EdgeInsets.only(
        left: 14,
        right: 14,
        bottom: MediaQuery.viewInsetsOf(context).bottom + 14,
      ),
      child: SafeArea(
        top: false,
        child: GlassSurface(
          blur: prefs.glassBlur + 6,
          color: tokens.surfaceElevated,
          borderRadius: BorderRadius.circular(24),
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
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
                const SizedBox(height: 16),
                Row(
                  children: [
                    Tooltip(
                      message: '点击更换头像',
                      child: MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: _pickAvatarFromGallery,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              TavernUserAvatar(
                                source: _avatarCtrl.text.trim().isEmpty
                                    ? user.avatarUrl
                                    : _avatarCtrl.text.trim(),
                                fallbackText: user.nickname,
                                accentColor: tokens.accent,
                                radius: 26,
                              ),
                              Positioned(
                                right: -2,
                                bottom: -2,
                                child: Container(
                                  width: 20,
                                  height: 20,
                                  decoration: BoxDecoration(
                                    color: tokens.accent,
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: Colors.white,
                                      width: 1.4,
                                    ),
                                  ),
                                  child: const Icon(
                                    Icons.photo_camera_rounded,
                                    size: 11,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '编辑旅人名片',
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            user.email,
                            style: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    FilledButton.tonalIcon(
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                      ),
                      onPressed:
                          _uploadingAvatar ? null : _pickAvatarFromGallery,
                      icon: _uploadingAvatar
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.photo_library_outlined, size: 15),
                      label: Text(
                        _uploadingAvatar ? '上传中' : '相册选图',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                _SheetField(
                  label: '旅人署名（对话中 {{user}} 的称呼）',
                  hint: '输入你的昵称…',
                  controller: _nicknameCtrl,
                ),
                const SizedBox(height: 12),
                _SheetField(
                  label: '自定义头像图片直链 URL（选填）',
                  hint: 'https://... 留空则使用默认二次元旅人头像',
                  controller: _avatarCtrl,
                ),
                const SizedBox(height: 12),
                _SheetField(
                  label: '默认玩家签名与人设 (User Persona)',
                  hint: '描述你在酒馆故事中的身份、性格或随身信物…',
                  controller: _personaCtrl,
                  minLines: 2,
                  maxLines: 4,
                ),
                const SizedBox(height: 12),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: _SheetField(
                        label: '🎂 旅人生日（MM-DD · 生日当天收到专属慢递与拍立得）',
                        hint: '例如 08-15（选填）',
                        controller: _birthdayCtrl,
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      key: const Key('profile_pick_birthday_btn'),
                      onPressed: _pickBirthday,
                      icon: const Icon(Icons.cake_outlined, size: 16),
                      label: const Text('选日期'),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () => Navigator.pop(context),
                        child: const Text('取消'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: tokens.accent,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        onPressed: () {
                          ref
                              .read(authControllerProvider.notifier)
                              .updatePersona(
                                nickname: _nicknameCtrl.text,
                                userPersona: _personaCtrl.text,
                                avatarUrl: _avatarCtrl.text,
                              );
                          final bdayRaw = _birthdayCtrl.text.trim();
                          final validBday = RegExp(
                                  r'^(0[1-9]|1[0-2])-(0[1-9]|[12][0-9]|3[01])$')
                              .hasMatch(bdayRaw);
                          RealtimeEasterEggService.saveBirthday(
                            validBday ? bdayRaw : '',
                          );
                          Navigator.pop(context);
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('旅人名片与人设已保存'),
                              duration: Duration(seconds: 1),
                            ),
                          );
                        },
                        child: const Text('保存资料'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SheetField extends StatelessWidget {
  const _SheetField({
    required this.label,
    required this.hint,
    required this.controller,
    this.minLines = 1,
    this.maxLines = 1,
  });

  final String label;
  final String hint;
  final TextEditingController controller;
  final int minLines;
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
        TextField(
          controller: controller,
          minLines: minLines,
          maxLines: maxLines,
          style: TextStyle(fontSize: 14, color: tokens.primaryText),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            hintStyle: TextStyle(
              fontSize: 13,
              color: tokens.secondaryText.withOpacityCompat(0.7),
            ),
            filled: true,
            fillColor:
                Colors.black.withOpacityCompat(tokens.isDark ? 0.22 : 0.04),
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
        ),
      ],
    );
  }
}
