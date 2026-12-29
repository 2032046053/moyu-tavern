import 'package:flutter/material.dart';

import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/arcadia_models.dart';

/// 连接原阿卡狄亚插件服务器（ArcadiaItemWorkshop-v2/v1）账号密码登录与注册弹窗。
/// 登录后直接驱动万界频道与兑换中心实时互通。
class ArcadiaExternalLoginDialog extends StatefulWidget {
  const ArcadiaExternalLoginDialog({
    super.key,
    required this.initialServerUrl,
    required this.initialUsername,
    required this.roseColor,
  });

  final String initialServerUrl;
  final String initialUsername;
  final Color roseColor;

  @override
  State<ArcadiaExternalLoginDialog> createState() =>
      _ArcadiaExternalLoginDialogState();
}

class _ArcadiaExternalLoginDialogState
    extends State<ArcadiaExternalLoginDialog> {
  late final TextEditingController _urlCtrl =
      TextEditingController(text: widget.initialServerUrl);
  late final TextEditingController _userCtrl =
      TextEditingController(text: widget.initialUsername);
  final TextEditingController _passCtrl = TextEditingController();

  bool _isRegister = false;
  bool _obscure = true;
  bool _submitting = false;
  bool _checking = false;
  String? _statusMsg;
  bool _statusIsError = false;

  @override
  void dispose() {
    _urlCtrl.dispose();
    _userCtrl.dispose();
    _passCtrl.dispose();
    super.dispose();
  }

  Future<void> _testHealth() async {
    final url = _urlCtrl.text.trim();
    if (url.isEmpty) {
      setState(() {
        _statusMsg = '请先填写原插件服务器地址（支持 https:// 或公网 http://）';
        _statusIsError = true;
      });
      return;
    }
    setState(() {
      _checking = true;
      _statusMsg = null;
    });
    try {
      final res = await TavernApiClient.instance.getJson(
        '/api/arcadia/external/status?serverUrl=${Uri.encodeQueryComponent(url)}',
      );
      if (!mounted) return;
      final reachable = res['reachable'] == true;
      final health = res['health'] is Map
          ? Map<String, dynamic>.from(res['health'] as Map)
          : const <String, dynamic>{};
      setState(() {
        _checking = false;
        _statusIsError = !reachable;
        _statusMsg = reachable
            ? '连通成功！服务：${health['service'] ?? 'arcadia'}  版本：${health['version'] ?? '已在线'}'
            : '无法连通：${res['error'] ?? '请检查服务器地址'}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _checking = false;
        _statusIsError = true;
        _statusMsg = '检测失败：$e';
      });
    }
  }

  Future<void> _submit() async {
    final url = _urlCtrl.text.trim();
    final uname = _userCtrl.text.trim();
    final pwd = _passCtrl.text;
    if (url.isEmpty || uname.isEmpty || pwd.isEmpty) {
      setState(() {
        _statusMsg = '请完整填写服务器地址、账号与密码';
        _statusIsError = true;
      });
      return;
    }
    if (_isRegister && pwd.length < 8) {
      setState(() {
        _statusMsg = '原插件 v2 服务器要求注册密码不少于 8 位';
        _statusIsError = true;
      });
      return;
    }
    setState(() {
      _submitting = true;
      _statusMsg = null;
    });
    try {
      final endpoint = _isRegister
          ? '/api/arcadia/external/register'
          : '/api/arcadia/external/login';
      final res = await TavernApiClient.instance.postJson(
        endpoint,
        <String, dynamic>{
          'serverUrl': url,
          'username': uname,
          'password': pwd,
        },
      );
      if (!mounted) return;
      final prof = res['profile'] is Map
          ? ArcadiaCreatorProfile.fromJson(
              Map<String, dynamic>.from(res['profile'] as Map),
            )
          : null;
      Navigator.of(context).pop(prof);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _statusIsError = true;
        _statusMsg = '${_isRegister ? '注册' : '登录'}失败：$e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.link_rounded, size: 18, color: widget.roseColor),
          const SizedBox(width: 6),
          const Expanded(
            child: Text(
              '连接原阿卡狄亚插件服务器',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 模式切换：登录 / 注册
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment<bool>(value: false, label: Text('账号密码登录')),
                  ButtonSegment<bool>(value: true, label: Text('注册原服账号')),
                ],
                selected: <bool>{_isRegister},
                onSelectionChanged: (s) =>
                    setState(() => _isRegister = s.first),
              ),
              const SizedBox(height: 10),
              Text(
                '登录成功后，万界频道与兑换中心将直接实时连接原插件服务器（支持 HTTPS 域名或公网 HTTP 服务器地址，由后端代理免跨域）。',
                style: TextStyle(
                  fontSize: 11.2,
                  height: 1.4,
                  color: tokens.secondaryText,
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      key: const Key('arcadia_ext_url_input'),
                      controller: _urlCtrl,
                      style: const TextStyle(fontSize: 12.2),
                      decoration: const InputDecoration(
                        labelText: '原插件服务器地址',
                        hintText: 'https://your-arcadia-v2.example.com',
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: _checking ? null : _testHealth,
                    child: Text(_checking ? '测速…' : '测连通',
                        style: const TextStyle(fontSize: 11.2)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  ActionChip(
                    visualDensity: VisualDensity.compact,
                    label: const Text('填入原 v1 社区服示例',
                        style: TextStyle(fontSize: 10.6)),
                    onPressed: () =>
                        _urlCtrl.text = 'http://154.36.164.139:8787',
                  ),
                ],
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('arcadia_ext_user_input'),
                controller: _userCtrl,
                style: const TextStyle(fontSize: 12.4),
                decoration: const InputDecoration(
                  labelText: '原插件账号（用户名）',
                  hintText: '3-32位字母/数字/下划线',
                  isDense: true,
                  prefixIcon: Icon(Icons.person_outline_rounded, size: 17),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('arcadia_ext_pass_input'),
                controller: _passCtrl,
                obscureText: _obscure,
                style: const TextStyle(fontSize: 12.4),
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: '密码',
                  hintText: _isRegister ? '至少 8 位密码' : '输入原服密码',
                  isDense: true,
                  prefixIcon: const Icon(Icons.lock_outline_rounded, size: 17),
                  suffixIcon: IconButton(
                    icon: Icon(
                      _obscure
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 16,
                    ),
                    onPressed: () => setState(() => _obscure = !_obscure),
                  ),
                ),
              ),
              if (_statusMsg != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(8),
                  decoration: BoxDecoration(
                    color: (_statusIsError
                            ? const Color(0xFFDC2626)
                            : const Color(0xFF10B981))
                        .withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _statusMsg!,
                    style: TextStyle(
                      fontSize: 11.4,
                      color: _statusIsError
                          ? const Color(0xFFF87171)
                          : const Color(0xFF34D399),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton.icon(
          key: const Key('arcadia_ext_login_submit_btn'),
          style: FilledButton.styleFrom(backgroundColor: widget.roseColor),
          onPressed: _submitting ? null : _submit,
          icon: _submitting
              ? const SizedBox(
                  width: 13,
                  height: 13,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white),
                )
              : Icon(
                  _isRegister
                      ? Icons.person_add_alt_1_rounded
                      : Icons.login_rounded,
                  size: 15,
                ),
          label: Text(_submitting
              ? '连接中…'
              : (_isRegister ? '注册并连接' : '登录并连接')),
        ),
      ],
    );
  }
}
