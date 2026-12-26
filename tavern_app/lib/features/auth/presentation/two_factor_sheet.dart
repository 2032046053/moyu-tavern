import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import 'auth_controller.dart';

/// 打开「双重验证 (2FA / TOTP)」安全管理弹窗
Future<void> showTwoFactorSettingsSheet(BuildContext context) {
  return showTavernAdaptiveModal<void>(
    context: context,
    desktopMaxWidth: 520,
    desktopMaxHeightFactor: 0.88,
    builder: (_) => const _TwoFactorSettingsSheet(),
  );
}

class _TwoFactorSettingsSheet extends ConsumerStatefulWidget {
  const _TwoFactorSettingsSheet();

  @override
  ConsumerState<_TwoFactorSettingsSheet> createState() =>
      _TwoFactorSettingsSheetState();
}

class _TwoFactorSettingsSheetState
    extends ConsumerState<_TwoFactorSettingsSheet> {
  bool _loading = false;
  String? _setupSecret;
  String? _setupOtpauthUri;
  List<String>? _freshBackupCodes;
  String? _errorText;

  final _enableCodeCtrl = TextEditingController();
  final _disablePwdCtrl = TextEditingController();
  final _disableCodeCtrl = TextEditingController();
  final _regenCodeCtrl = TextEditingController();

  @override
  void dispose() {
    _enableCodeCtrl.dispose();
    _disablePwdCtrl.dispose();
    _disableCodeCtrl.dispose();
    _regenCodeCtrl.dispose();
    super.dispose();
  }

  Future<void> _startSetup() async {
    setState(() {
      _loading = true;
      _errorText = null;
    });
    final res = await ref.read(authControllerProvider.notifier).setupTwoFactor();
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res.error != null) {
        _errorText = res.error;
      } else if (res.data != null) {
        _setupSecret = (res.data!['secret'] ?? '').toString();
        _setupOtpauthUri = (res.data!['otpauthUri'] ?? '').toString();
      }
    });
  }

  Future<void> _confirmEnable() async {
    final code = _enableCodeCtrl.text.trim();
    if (code.length < 6) {
      setState(() => _errorText = '请输入验证器 APP 生成的 6 位数字动态码');
      return;
    }
    setState(() {
      _loading = true;
      _errorText = null;
    });
    final res =
        await ref.read(authControllerProvider.notifier).enableTwoFactor(code);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res.error != null) {
        _errorText = res.error;
      } else {
        _freshBackupCodes = res.backupCodes;
        _setupSecret = null;
        _setupOtpauthUri = null;
        _enableCodeCtrl.clear();
      }
    });
  }

  Future<void> _confirmDisable() async {
    if (_disablePwdCtrl.text.length < 6) {
      setState(() => _errorText = '请输入当前登录密码');
      return;
    }
    if (_disableCodeCtrl.text.trim().isEmpty) {
      setState(() => _errorText = '请输入 6 位动态码或备用恢复码');
      return;
    }
    setState(() {
      _loading = true;
      _errorText = null;
    });
    final err = await ref.read(authControllerProvider.notifier).disableTwoFactor(
          password: _disablePwdCtrl.text,
          code: _disableCodeCtrl.text,
        );
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (err != null) {
        _errorText = err;
      } else {
        _freshBackupCodes = null;
        _disablePwdCtrl.clear();
        _disableCodeCtrl.clear();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('已关闭双重验证 (2FA)')),
        );
      }
    });
  }

  Future<void> _regenerateBackups() async {
    final code = _regenCodeCtrl.text.trim();
    if (code.length < 6) {
      setState(() => _errorText = '请输入当前 6 位动态码以重新生成备用恢复码');
      return;
    }
    setState(() {
      _loading = true;
      _errorText = null;
    });
    final res = await ref
        .read(authControllerProvider.notifier)
        .regenerateTwoFactorBackupCodes(code);
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res.error != null) {
        _errorText = res.error;
      } else {
        _freshBackupCodes = res.backupCodes;
        _regenCodeCtrl.clear();
      }
    });
  }

  Future<void> _copy(String text, String tip) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(tip)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final user = ref.watch(authControllerProvider).user;
    final isGuest = user == null || user.isGuest;
    final enabled = user?.twoFactorEnabled == true;
    final isDialogMode = isTabletOrDesktopLayout(context);

    return GlassSurface(
      blur: (prefs.glassBlur + 6).clamp(14.0, 22.0),
      color: tokens.surfaceElevated.withOpacityCompat(
        tokens.isDark ? 0.88 : 0.95,
      ),
      borderColor: tokens.accent.withOpacityCompat(0.32),
      borderRadius: isDialogMode
          ? BorderRadius.circular(24)
          : const BorderRadius.vertical(top: Radius.circular(24)),
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.86,
          ),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(
                bottom: isDialogMode ? 0 : MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  isDialogMode ? 22 : 18,
                  isDialogMode ? 18 : 14,
                  isDialogMode ? 22 : 18,
                  22,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!isDialogMode)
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
                Row(
                  children: [
                    Icon(
                      Icons.verified_user_rounded,
                      size: 21,
                      color: enabled ? const Color(0xFF10B981) : tokens.accent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '双重验证 (2FA) 账号保护',
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: (enabled
                                ? const Color(0xFF10B981)
                                : tokens.secondaryText)
                            .withOpacityCompat(0.16),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        enabled ? '已开启' : '未开启',
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w700,
                          color: enabled
                              ? const Color(0xFF10B981)
                              : tokens.secondaryText,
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
                const SizedBox(height: 8),
                Text(
                  '开启后，每次登录除了密码外还需输入验证器 APP（Google / Microsoft Authenticator / Apple 密码 / 1Password）生成的 6 位动态码，彻底防止账号被盗。',
                  style: TextStyle(
                    fontSize: 12.3,
                    height: 1.5,
                    color: tokens.secondaryText,
                  ),
                ),
                const SizedBox(height: 14),

                if (_errorText != null) ...[
                  Container(
                    padding: const EdgeInsets.all(10),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: Colors.redAccent.withOpacityCompat(0.14),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: Colors.redAccent.withOpacityCompat(0.35),
                      ),
                    ),
                    child: Text(
                      _errorText!,
                      style: const TextStyle(
                        fontSize: 12.2,
                        color: Colors.redAccent,
                      ),
                    ),
                  ),
                ],

                // 刚生成的 8 组一次性备用恢复码展示卡
                if (_freshBackupCodes != null &&
                    _freshBackupCodes!.isNotEmpty) ...[
                  Container(
                    padding: const EdgeInsets.all(14),
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: const Color(0xFF10B981).withOpacityCompat(0.10),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: const Color(0xFF10B981).withOpacityCompat(0.38),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          '请立即保存这 8 组一次性备用恢复码（仅展示本次）',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF10B981),
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '若手机丢失或换机，可用其中任意一组替代动态码登录，每组仅可使用一次。',
                          style: TextStyle(
                            fontSize: 12.6,
                            color: tokens.secondaryText,
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: _freshBackupCodes!
                              .map(
                                (c) => Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: tokens.surfaceElevated,
                                    borderRadius: BorderRadius.circular(8),
                                    border: Border.all(
                                      color: tokens.glassBorder,
                                    ),
                                  ),
                                  child: Text(
                                    c,
                                    style: TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w700,
                                      color: tokens.primaryText,
                                    ),
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                        const SizedBox(height: 10),
                        FilledButton.tonalIcon(
                          onPressed: () => _copy(
                            _freshBackupCodes!.join('\n'),
                            '已复制全部 8 组备用恢复码，请妥善保存到备忘录',
                          ),
                          icon: const Icon(Icons.copy_all_rounded, size: 16),
                          label: const Text('一键复制全部备用恢复码'),
                        ),
                      ],
                    ),
                  ),
                ],

                if (isGuest)
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: tokens.surfaceGlass,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: tokens.glassBorder),
                    ),
                    child: Text(
                      '当前为游客体验账号，请先注册或登录正式邮箱账号后再开启双重验证 (2FA)。',
                      style: TextStyle(
                        fontSize: 13,
                        color: tokens.secondaryText,
                      ),
                    ),
                  )
                else if (!enabled) ...[
                  if (_setupSecret == null)
                    FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: tokens.accent,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: _loading ? null : _startSetup,
                      icon: const Icon(Icons.security_rounded, size: 18),
                      label: Text(_loading ? '正在生成密钥…' : '开始绑定验证器 (开启 2FA)'),
                    )
                  else ...[
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: tokens.surfaceGlass,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: tokens.glassBorder),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            '第 1 步：复制下方密钥，在验证器 APP 中选择「手动输入设置密钥」（基于时间 TOTP）',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.scaffoldBg,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: tokens.glassBorder),
                            ),
                            child: SelectableText(
                              _setupSecret!,
                              style: TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 1.2,
                                color: tokens.accent,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: () => _copy(
                                    _setupSecret!,
                                    '已复制 2FA 密钥，请粘贴到验证器 APP 中',
                                  ),
                                  icon: const Icon(Icons.copy_rounded, size: 15),
                                  label: const Text('复制密钥'),
                                ),
                              ),
                              if (_setupOtpauthUri != null &&
                                  _setupOtpauthUri!.isNotEmpty) ...[
                                const SizedBox(width: 8),
                                Expanded(
                                  child: OutlinedButton.icon(
                                    onPressed: () => _copy(
                                      _setupOtpauthUri!,
                                      '已复制 otpauth 链接',
                                    ),
                                    icon: const Icon(
                                      Icons.link_rounded,
                                      size: 15,
                                    ),
                                    label: const Text('复制 URI'),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          const SizedBox(height: 14),
                          Text(
                            '第 2 步：输入验证器 APP 当前显示的 6 位动态数字完成绑定',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextField(
                            controller: _enableCodeCtrl,
                            keyboardType: TextInputType.number,
                            maxLength: 6,
                            style: TextStyle(
                              fontSize: 16,
                              letterSpacing: 4,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                            decoration: InputDecoration(
                              isDense: true,
                              counterText: '',
                              hintText: '输入 6 位动态验证码',
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(11),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          FilledButton(
                            style: FilledButton.styleFrom(
                              backgroundColor: tokens.accent,
                              foregroundColor: Colors.white,
                              padding: const EdgeInsets.symmetric(vertical: 12),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(12),
                              ),
                            ),
                            onPressed: _loading ? null : _confirmEnable,
                            child: Text(_loading ? '验证中…' : '确认并开启双重验证'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ] else ...[
                  // 已开启 2FA：重生成备用码 + 关闭 2FA
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: tokens.surfaceGlass,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: tokens.glassBorder),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          '重新生成备用恢复码（旧恢复码将立即失效）',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _regenCodeCtrl,
                                keyboardType: TextInputType.number,
                                maxLength: 6,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: tokens.primaryText,
                                ),
                                decoration: InputDecoration(
                                  isDense: true,
                                  counterText: '',
                                  hintText: '输入当前 6 位动态码',
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            FilledButton.tonal(
                              onPressed: _loading ? null : _regenerateBackups,
                              child: const Text('重新生成'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: Colors.redAccent.withOpacityCompat(0.06),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: Colors.redAccent.withOpacityCompat(0.28),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          '关闭双重验证 (2FA)',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: Colors.redAccent,
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _disablePwdCtrl,
                          obscureText: true,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: tokens.primaryText,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '输入当前登录密码',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _disableCodeCtrl,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: tokens.primaryText,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: '输入 6 位动态码或备用恢复码',
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                        ),
                        const SizedBox(height: 10),
                        OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.redAccent,
                            side: BorderSide(
                              color: Colors.redAccent.withOpacityCompat(0.5),
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: _loading ? null : _confirmDisable,
                          child: Text(_loading ? '处理中…' : '确认关闭双重验证'),
                        ),
                      ],
                    ),
                  ),
                ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
