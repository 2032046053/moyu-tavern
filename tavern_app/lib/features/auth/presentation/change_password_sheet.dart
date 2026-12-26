import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import 'auth_controller.dart';

/// 修改登录密码毛玻璃自适应面板（移动端底栏抽屉 / 平板桌面端居中琉璃弹窗）
void showChangePasswordSheet(BuildContext context) {
  showTavernAdaptiveModal<void>(
    context: context,
    desktopMaxWidth: 460,
    desktopMaxHeightFactor: 0.82,
    builder: (_) => const _ChangePasswordSheet(),
  );
}

class _ChangePasswordSheet extends ConsumerStatefulWidget {
  const _ChangePasswordSheet();

  @override
  ConsumerState<_ChangePasswordSheet> createState() =>
      _ChangePasswordSheetState();
}

class _ChangePasswordSheetState extends ConsumerState<_ChangePasswordSheet> {
  final _oldCtrl = TextEditingController();
  final _newCtrl = TextEditingController();
  final _confirmCtrl = TextEditingController();
  bool _obscure = true;
  String? _errorText;

  @override
  void dispose() {
    _oldCtrl.dispose();
    _newCtrl.dispose();
    _confirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleSave() async {
    final err = await ref.read(authControllerProvider.notifier).changePassword(
          oldPassword: _oldCtrl.text,
          newPassword: _newCtrl.text,
          confirmPassword: _confirmCtrl.text,
        );
    if (!mounted) return;
    if (err != null) {
      setState(() => _errorText = err);
      return;
    }
    Navigator.pop(context);
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('登录密码已更新'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final isGuest = ref.watch(authControllerProvider).user?.isGuest ?? false;
    final isDialogMode = isTabletOrDesktopLayout(context);

    final content = GlassSurface(
      blur: (prefs.glassBlur + 6).clamp(14.0, 22.0),
      color: tokens.surfaceElevated.withOpacityCompat(
        tokens.isDark ? 0.88 : 0.95,
      ),
      borderColor: tokens.accent.withOpacityCompat(0.32),
      borderRadius: BorderRadius.circular(24),
      padding: EdgeInsets.fromLTRB(
        isDialogMode ? 22 : 20,
        isDialogMode ? 18 : 14,
        isDialogMode ? 22 : 20,
        20,
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (!isDialogMode) ...[
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: tokens.secondaryText.withOpacityCompat(0.35),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              Row(
                children: [
                  Icon(Icons.lock_reset_rounded, color: tokens.accent, size: 22),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      isGuest ? '为当前游客账号设置密码' : '修改登录密码',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 19,
                      color: tokens.secondaryText,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                  if (isDialogMode)
                    IconButton(
                      tooltip: '关闭',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.pop(context),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 19,
                        color: tokens.secondaryText,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 14),
              if (!isGuest) ...[
                _PasswordInput(
                  controller: _oldCtrl,
                  hint: '输入原登录密码',
                  obscure: _obscure,
                ),
                const SizedBox(height: 12),
              ],
              _PasswordInput(
                controller: _newCtrl,
                hint: '输入新密码（至少 6 位）',
                obscure: _obscure,
              ),
              const SizedBox(height: 12),
              _PasswordInput(
                controller: _confirmCtrl,
                hint: '再次确认新密码',
                obscure: _obscure,
              ),
              if (_errorText != null) ...[
                const SizedBox(height: 10),
                Text(
                  _errorText!,
                  style: const TextStyle(fontSize: 12.5, color: Colors.redAccent),
                ),
              ],
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(context),
                      style: OutlinedButton.styleFrom(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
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
                      onPressed: _handleSave,
                      child: const Text('确认更新'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (isDialogMode) return content;
    return Padding(
      padding: EdgeInsets.only(
        left: 14,
        right: 14,
        bottom: MediaQuery.viewInsetsOf(context).bottom + 14,
      ),
      child: SafeArea(
        top: false,
        child: content,
      ),
    );
  }
}

class _PasswordInput extends StatelessWidget {
  const _PasswordInput({
    required this.controller,
    required this.hint,
    required this.obscure,
  });

  final TextEditingController controller;
  final String hint;
  final bool obscure;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return TextField(
      controller: controller,
      obscureText: obscure,
      style: TextStyle(fontSize: 14.5, color: tokens.primaryText),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        hintStyle: TextStyle(
          fontSize: 13.5,
          color: tokens.secondaryText.withOpacityCompat(0.75),
        ),
        filled: true,
        fillColor: Colors.black.withOpacityCompat(tokens.isDark ? 0.22 : 0.04),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 13,
          vertical: 12,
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
