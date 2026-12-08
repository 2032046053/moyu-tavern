import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/theme/tavern_theme.dart';
import 'auth_controller.dart';

/// 二次元立绘毛玻璃氛围风：登录 / 注册一体化页面
class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key});

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  bool _isRegisterMode = false;
  bool _obscurePassword = true;
  bool _obscureConfirm = true;
  String _selectedGender = 'female'; // 默认提供清晰选择，用户可点选男生/女生

  final _nicknameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  final _totpController = TextEditingController();

  @override
  void dispose() {
    _nicknameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    _totpController.dispose();
    super.dispose();
  }

  void _toggleMode(bool toRegister) {
    if (_isRegisterMode == toRegister) return;
    ref.read(authControllerProvider.notifier).clearError();
    setState(() => _isRegisterMode = toRegister);
  }

  Future<void> _submit() async {
    FocusScope.of(context).unfocus();
    final authState = ref.read(authControllerProvider);
    final notifier = ref.read(authControllerProvider.notifier);

    if (authState.requires2fa) {
      await notifier.verifyTwoFactorLogin(_totpController.text);
      return;
    }

    if (_isRegisterMode) {
      await notifier.register(
        nickname: _nicknameController.text,
        email: _emailController.text,
        password: _passwordController.text,
        confirmPassword: _confirmController.text,
        gender: _selectedGender,
      );
    } else {
      final ok = await notifier.login(
        email: _emailController.text,
        password: _passwordController.text,
      );
      if (!ok && ref.read(authControllerProvider).requires2fa) {
        _totpController.clear();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final authState = ref.watch(authControllerProvider);

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 随当前主题联动的二次元氛围背景（暗色星夜 / 浅色柔光渐变）
          RepaintBoundary(
            child: tokens.isDark
                ? const _AuthAtmosphereBackground()
                : _AuthSoftThemeBackground(tokens: tokens),
          ),

          // 2. 居中毛玻璃登录/注册主体卡片（顶部预留 54px 避免与右上角主题胶囊重叠）
          SafeArea(
            child: Center(
              child: SingleChildScrollView(
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(20, 54, 20, 28),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 品牌徽章（联动当前选中的应用图标：少女款 / 金发帅哥款）
                      Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: Colors.white.withOpacityCompat(0.45),
                            width: 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: tokens.accent.withOpacityCompat(0.28),
                              blurRadius: 24,
                              spreadRadius: 2,
                            ),
                          ],
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: Image.asset(
                          (_isRegisterMode && _selectedGender == 'female')
                              ? AppIconStyle.blondePrince.previewAsset
                              : (_isRegisterMode && _selectedGender == 'male')
                                  ? AppIconStyle.girl.previewAsset
                                  : prefs.appIconStyle.previewAsset,
                          fit: BoxFit.cover,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        '墨屿酒馆',
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                          letterSpacing: 1.2,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '推开木门，今夜的故事由你执笔',
                        style: TextStyle(
                          fontSize: 13,
                          color: tokens.secondaryText,
                          letterSpacing: 0.3,
                        ),
                      ),
                      const SizedBox(height: 26),

                      // 毛玻璃表单容器
                      GlassSurface(
                        blur: prefs.glassBlur + 4,
                        borderRadius: BorderRadius.circular(26),
                        padding: const EdgeInsets.fromLTRB(20, 18, 20, 22),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (authState.requires2fa) ...[
                              Row(
                                children: [
                                  Icon(
                                    Icons.verified_user_rounded,
                                    size: 20,
                                    color: tokens.accent,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '双重验证 (2FA) 安全核验',
                                      style: TextStyle(
                                        fontSize: 15.5,
                                        fontWeight: FontWeight.w700,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 6),
                              Text(
                                '请打开手机验证器 APP（如 Google / Microsoft Authenticator / Apple 密码），输入 6 位动态验证码，或输入 8 位备用恢复码。',
                                style: TextStyle(
                                  fontSize: 12.2,
                                  height: 1.5,
                                  color: tokens.secondaryText,
                                ),
                              ),
                              const SizedBox(height: 14),
                              _GlassTextField(
                                controller: _totpController,
                                hintText: '6 位动态验证码 或 XXXX-XXXX 备用码',
                                prefixIcon: Icons.pin_outlined,
                              ),
                            ] else ...[
                              // 登录 / 注册切换滑槽
                              Container(
                                padding: const EdgeInsets.all(4),
                                decoration: BoxDecoration(
                                  color: Colors.black.withOpacityCompat(
                                    tokens.isDark ? 0.28 : 0.06,
                                  ),
                                  borderRadius: BorderRadius.circular(14),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: _ModeTabButton(
                                        label: '账号登录',
                                        selected: !_isRegisterMode,
                                        accent: tokens.accent,
                                        onTap: () => _toggleMode(false),
                                      ),
                                    ),
                                    Expanded(
                                      child: _ModeTabButton(
                                        label: '注册新旅人',
                                        selected: _isRegisterMode,
                                        accent: tokens.accent,
                                        onTap: () => _toggleMode(true),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 18),

                              // 注册专属：酒馆昵称 + 性别选择（自动定制专属主题与 APP 图标）
                              AnimatedSize(
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutCubic,
                                child: _isRegisterMode
                                    ? Padding(
                                        padding:
                                            const EdgeInsets.only(bottom: 13),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          children: [
                                            _GlassTextField(
                                              controller: _nicknameController,
                                              hintText:
                                                  '酒馆昵称（对话中 {{user}} 的称呼）',
                                              prefixIcon: Icons.badge_outlined,
                                            ),
                                            const SizedBox(height: 11),
                                            Row(
                                              children: [
                                                Expanded(
                                                  child: _GenderChoiceTile(
                                                    label: '我是男生',
                                                    sub: '少女主题 · 默认图标',
                                                    icon: Icons.male_rounded,
                                                    selected: _selectedGender ==
                                                        'male',
                                                    accent:
                                                        const Color(0xFF3B82F6),
                                                    onTap: () => setState(() =>
                                                        _selectedGender =
                                                            'male'),
                                                  ),
                                                ),
                                                const SizedBox(width: 10),
                                                Expanded(
                                                  child: _GenderChoiceTile(
                                                    label: '我是女生',
                                                    sub: '男神主题 · 帅哥图标',
                                                    icon: Icons.female_rounded,
                                                    selected: _selectedGender ==
                                                        'female',
                                                    accent:
                                                        const Color(0xFFFB7299),
                                                    onTap: () => setState(() =>
                                                        _selectedGender =
                                                            'female'),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ],
                                        ),
                                      )
                                    : const SizedBox.shrink(),
                              ),

                              // 邮箱输入
                              _GlassTextField(
                                controller: _emailController,
                                hintText: '邮箱地址（如 name@moyubooks.icu）',
                                prefixIcon: Icons.alternate_email_rounded,
                                keyboardType: TextInputType.emailAddress,
                              ),
                              const SizedBox(height: 13),

                              // 密码输入
                              _GlassTextField(
                                controller: _passwordController,
                                hintText: '登录密码（至少 6 位）',
                                prefixIcon: Icons.lock_outline_rounded,
                                obscureText: _obscurePassword,
                                suffixIcon: IconButton(
                                  icon: Icon(
                                    _obscurePassword
                                        ? Icons.visibility_off_outlined
                                        : Icons.visibility_outlined,
                                    size: 18,
                                    color: tokens.secondaryText,
                                  ),
                                  onPressed: () => setState(
                                    () => _obscurePassword = !_obscurePassword,
                                  ),
                                ),
                              ),

                              // 注册专属：确认密码
                              AnimatedSize(
                                duration: const Duration(milliseconds: 220),
                                curve: Curves.easeOutCubic,
                                child: _isRegisterMode
                                    ? Padding(
                                        padding: const EdgeInsets.only(top: 13),
                                        child: _GlassTextField(
                                          controller: _confirmController,
                                          hintText: '再次确认密码',
                                          prefixIcon:
                                              Icons.verified_user_outlined,
                                          obscureText: _obscureConfirm,
                                          suffixIcon: IconButton(
                                            icon: Icon(
                                              _obscureConfirm
                                                  ? Icons
                                                      .visibility_off_outlined
                                                  : Icons.visibility_outlined,
                                              size: 18,
                                              color: tokens.secondaryText,
                                            ),
                                            onPressed: () => setState(
                                              () => _obscureConfirm =
                                                  !_obscureConfirm,
                                            ),
                                          ),
                                        ),
                                      )
                                    : const SizedBox.shrink(),
                              ),
                            ],

                            // 错误提示条
                            if (authState.errorMessage != null) ...[
                              const SizedBox(height: 12),
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.redAccent.withOpacityCompat(0.16),
                                  borderRadius: BorderRadius.circular(10),
                                  border: Border.all(
                                    color:
                                        Colors.redAccent.withOpacityCompat(0.4),
                                  ),
                                ),
                                child: Text(
                                  authState.errorMessage!,
                                  style: const TextStyle(
                                    fontSize: 12.5,
                                    color: Colors.redAccent,
                                  ),
                                ),
                              ),
                            ],

                            const SizedBox(height: 20),

                            // 主提交按钮
                            SizedBox(
                              height: 48,
                              child: FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: tokens.accent,
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(15),
                                  ),
                                ),
                                onPressed:
                                    authState.isSubmitting ? null : _submit,
                                child: authState.isSubmitting
                                    ? const SizedBox(
                                        width: 20,
                                        height: 20,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2.2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : Text(
                                        authState.requires2fa
                                            ? '验证并登录'
                                            : (_isRegisterMode
                                                ? '创建账号并推门入座'
                                                : '进入墨屿酒馆'),
                                        style: const TextStyle(
                                          fontSize: 15,
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: 0.4,
                                        ),
                                      ),
                              ),
                            ),
                            if (authState.requires2fa) ...[
                              const SizedBox(height: 6),
                              TextButton(
                                onPressed: () {
                                  _totpController.clear();
                                  ref
                                      .read(authControllerProvider.notifier)
                                      .cancelTwoFactorLogin();
                                },
                                child: Text(
                                  '返回重新输入账号密码',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ),
                            ],

                            const SizedBox(height: 12),

                            // 游客免登录快捷体验入口
                            TextButton.icon(
                              onPressed: authState.isSubmitting
                                  ? null
                                  : () => ref
                                      .read(authControllerProvider.notifier)
                                      .enterAsGuest(),
                              icon: Icon(
                                Icons.explore_outlined,
                                size: 17,
                                color: tokens.secondaryText,
                              ),
                              label: Text(
                                '游客免登录抢先体验',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: tokens.secondaryText,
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
            ),
          ),

          // 3. 顶部右上角主题快速切换胶囊（置于顶层确保始终可点击且不遮挡表单）
          SafeArea(
            child: Align(
              alignment: Alignment.topRight,
              child: Padding(
                padding: const EdgeInsets.only(top: 10, right: 16),
                child: TavernPressScale(
                  pressedScale: 0.95,
                  child: GestureDetector(
                    onTap: () {
                      final values = TavernThemePreset.values;
                      final next = values[
                          (values.indexOf(prefs.preset) + 1) % values.length];
                      ref.read(uiPreferencesProvider.notifier).setPreset(next);
                    },
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 168),
                      child: GlassSurface(
                        blur: 12,
                        borderRadius: BorderRadius.circular(999),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.auto_awesome_rounded,
                              size: 13.5,
                              color: tokens.accent,
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                prefs.preset.label,
                                maxLines: 1,
                                softWrap: false,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.8,
                                  color: tokens.primaryText,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ModeTabButton extends StatelessWidget {
  const _ModeTabButton({
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.symmetric(vertical: 9),
        decoration: BoxDecoration(
          color: selected ? accent.withOpacityCompat(0.28) : Colors.transparent,
          borderRadius: BorderRadius.circular(11),
          border: selected
              ? Border.all(color: accent.withOpacityCompat(0.55), width: 0.9)
              : null,
        ),
        alignment: Alignment.center,
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? tokens.primaryText : tokens.secondaryText,
          ),
        ),
      ),
    );
  }
}

class _GlassTextField extends StatelessWidget {
  const _GlassTextField({
    required this.controller,
    required this.hintText,
    required this.prefixIcon,
    this.obscureText = false,
    this.keyboardType,
    this.suffixIcon,
  });

  final TextEditingController controller;
  final String hintText;
  final IconData prefixIcon;
  final bool obscureText;
  final TextInputType? keyboardType;
  final Widget? suffixIcon;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      decoration: BoxDecoration(
        color: Colors.black.withOpacityCompat(tokens.isDark ? 0.24 : 0.04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: TextField(
        controller: controller,
        obscureText: obscureText,
        keyboardType: keyboardType,
        style: TextStyle(fontSize: 14.5, color: tokens.primaryText),
        decoration: InputDecoration(
          hintText: hintText,
          hintStyle: TextStyle(
            fontSize: 13.5,
            color: tokens.secondaryText.withOpacityCompat(0.75),
          ),
          prefixIcon: Icon(prefixIcon, size: 19, color: tokens.secondaryText),
          suffixIcon: suffixIcon,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 13,
          ),
        ),
      ),
    );
  }
}

class _AuthAtmosphereBackground extends StatelessWidget {
  const _AuthAtmosphereBackground();

  @override
  Widget build(BuildContext context) {
    return const Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color(0xFF1A1333),
                Color(0xFF281B47),
                Color(0xFF0D111E),
              ],
            ),
          ),
        ),
        CustomPaint(
          painter: _StarlightPainter(),
        ),
      ],
    );
  }
}

class _AuthSoftThemeBackground extends StatelessWidget {
  const _AuthSoftThemeBackground({required this.tokens});

  final TavernThemeTokens tokens;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: tokens.homePatternColors.length >= 2
                  ? tokens.homePatternColors
                  : [tokens.scaffoldBg, tokens.surfaceElevated],
            ),
          ),
        ),
        Positioned(
          top: -80,
          right: -60,
          child: Container(
            width: 260,
            height: 260,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  tokens.accent.withOpacityCompat(0.22),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
        Positioned(
          bottom: -90,
          left: -70,
          child: Container(
            width: 280,
            height: 280,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(
                colors: [
                  tokens.secondaryAccent.withOpacityCompat(0.18),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _StarlightPainter extends CustomPainter {
  const _StarlightPainter();
  @override
  void paint(Canvas canvas, Size size) {
    final rng = math.Random(108);
    final aura1 = Paint()
      ..shader = RadialGradient(
        colors: [
          const Color(0xFF9D8CFF).withOpacityCompat(0.28),
          Colors.transparent,
        ],
      ).createShader(
        Rect.fromCircle(
          center: Offset(size.width * 0.8, size.height * 0.16),
          radius: size.width * 0.65,
        ),
      );
    canvas.drawRect(Offset.zero & size, aura1);

    final aura2 = Paint()
      ..shader = RadialGradient(
        colors: [
          const Color(0xFFFF7EB6).withOpacityCompat(0.16),
          Colors.transparent,
        ],
      ).createShader(
        Rect.fromCircle(
          center: Offset(size.width * 0.15, size.height * 0.78),
          radius: size.width * 0.6,
        ),
      );
    canvas.drawRect(Offset.zero & size, aura2);

    for (var i = 0; i < 28; i++) {
      final dx = rng.nextDouble() * size.width;
      final dy = rng.nextDouble() * size.height;
      final r = 1.0 + rng.nextDouble() * 2.6;
      final paint = Paint()
        ..color = Colors.white.withOpacityCompat(0.08 + rng.nextDouble() * 0.2);
      canvas.drawCircle(Offset(dx, dy), r, paint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class _GenderChoiceTile extends StatelessWidget {
  const _GenderChoiceTile({
    required this.label,
    required this.sub,
    required this.icon,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final String sub;
  final IconData icon;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return InkWell(
      borderRadius: BorderRadius.circular(13),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        decoration: BoxDecoration(
          color: selected
              ? accent.withOpacityCompat(tokens.isDark ? 0.24 : 0.14)
              : tokens.surfaceGlass,
          borderRadius: BorderRadius.circular(13),
          border: Border.all(
            color: selected ? accent : tokens.glassBorder,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Row(
          children: [
            Icon(
              icon,
              size: 19,
              color: selected ? accent : tokens.secondaryText,
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: selected ? tokens.primaryText : tokens.secondaryText,
                    ),
                  ),
                  Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      color: selected ? accent : tokens.secondaryText,
                    ),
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
