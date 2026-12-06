import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme/tavern_theme.dart';
import 'auth_controller.dart';

/// 旅人个人名片与 {{user}} 人设弹窗面板（从首页头像点击打开）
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
  late final TextEditingController _personaCtrl;

  @override
  void initState() {
    super.initState();
    final user = ref.read(authControllerProvider).user;
    _nicknameCtrl = TextEditingController(text: user?.nickname ?? '');
    _personaCtrl = TextEditingController(text: user?.userPersona ?? '');
  }

  @override
  void dispose() {
    _nicknameCtrl.dispose();
    _personaCtrl.dispose();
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
                  CircleAvatar(
                    radius: 23,
                    backgroundColor: tokens.accent.withOpacityCompat(0.24),
                    child: Text(
                      user.nickname.characters.first,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                        color: tokens.accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(
                              user.nickname,
                              style: TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: tokens.primaryText,
                              ),
                            ),
                            if (user.isGuest) ...[
                              const SizedBox(width: 8),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7,
                                  vertical: 2,
                                ),
                                decoration: BoxDecoration(
                                  color: tokens.accent.withOpacityCompat(0.18),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '游客模式',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    color: tokens.accent,
                                  ),
                                ),
                              ),
                            ],
                          ],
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
                ],
              ),
              const SizedBox(height: 18),
              Text(
                '旅人署名 ({{user}})',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: tokens.secondaryText,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _nicknameCtrl,
                style: TextStyle(fontSize: 14.5, color: tokens.primaryText),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '酒馆角色对你的称呼',
                  filled: true,
                  fillColor: Colors.black.withOpacityCompat(
                    tokens.isDark ? 0.22 : 0.04,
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
              const SizedBox(height: 14),
              Text(
                '默认玩家人设 (User Persona)',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: tokens.secondaryText,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: _personaCtrl,
                minLines: 2,
                maxLines: 4,
                style: TextStyle(fontSize: 14, color: tokens.primaryText),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '描述你在酒馆故事中的外貌、性格或背景…',
                  filled: true,
                  fillColor: Colors.black.withOpacityCompat(
                    tokens.isDark ? 0.22 : 0.04,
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
              const SizedBox(height: 18),
              Row(
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.redAccent,
                      side: BorderSide(
                        color: Colors.redAccent.withOpacityCompat(0.45),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () {
                      Navigator.pop(context);
                      ref.read(authControllerProvider.notifier).logout();
                    },
                    icon: const Icon(Icons.logout_rounded, size: 17),
                    label: Text(user.isGuest ? '去登录/注册' : '退出登录'),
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
                        ref.read(authControllerProvider.notifier).updatePersona(
                              nickname: _nicknameCtrl.text,
                              userPersona: _personaCtrl.text,
                            );
                        Navigator.pop(context);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('旅人名片与人设已保存'),
                            duration: Duration(seconds: 1),
                          ),
                        );
                      },
                      child: const Text('保存人设'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
