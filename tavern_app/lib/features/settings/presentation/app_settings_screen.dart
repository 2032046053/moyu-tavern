import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../auth/presentation/change_password_sheet.dart';
import '../../auth/presentation/user_profile_sheet.dart';

/// 全局设置与外观偏好页面（从左侧个人抽屉「设置」进入）
class AppSettingsScreen extends ConsumerWidget {
  const AppSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);
    final user = ref.watch(authControllerProvider).user;

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
          onPressed: () => context.pop(),
        ),
        title: const Text(
          '外观与全局设置',
          style: TextStyle(fontSize: 17.5, fontWeight: FontWeight.w700),
        ),
      ),
      body: ListView(
        physics: const BouncingScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(18, 8, 18, 32),
        children: [
          // 1. 视觉风格偏好选择
          _SettingsGroupCard(
            title: '主题与视觉风格',
            blur: prefs.glassBlur,
            children: TavernThemePreset.values.map((preset) {
              final selected = prefs.preset == preset;
              return RadioListTile<TavernThemePreset>(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: preset,
                groupValue: prefs.preset,
                activeColor: tokens.accent,
                title: Text(
                  preset.label,
                  style: TextStyle(
                    fontSize: 14.5,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: tokens.primaryText,
                  ),
                ),
                subtitle: Text(
                  preset.subtitle,
                  style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                ),
                onChanged: (val) {
                  if (val != null) prefsNotifier.setPreset(val);
                },
              );
            }).toList(),
          ),

          const SizedBox(height: 16),

          // 2. 阅读排版与立绘细节参数
          _SettingsGroupCard(
            title: '对话排版与毛玻璃微调',
            blur: prefs.glassBlur,
            children: [
              SegmentedButton<ReadingMode>(
                segments: const [
                  ButtonSegment(
                    value: ReadingMode.immersive,
                    label: Text('沉浸小说模式'),
                    icon: Icon(Icons.auto_stories_outlined, size: 16),
                  ),
                  ButtonSegment(
                    value: ReadingMode.bubble,
                    label: Text('现代气泡模式'),
                    icon: Icon(Icons.chat_bubble_outline_rounded, size: 16),
                  ),
                ],
                selected: {prefs.readingMode},
                onSelectionChanged: (s) =>
                    prefsNotifier.setReadingMode(s.first),
              ),
              const SizedBox(height: 16),
              _SettingSlider(
                label: '默认正文字号',
                valueLabel: prefs.fontSize.toStringAsFixed(1),
                value: prefs.fontSize,
                min: 13.0,
                max: 21.0,
                accent: tokens.accent,
                onChanged: prefsNotifier.setFontSize,
              ),
              _SettingSlider(
                label: '聊天页立绘压暗遮罩',
                valueLabel: '${(prefs.backdropDim * 100).round()}%',
                value: prefs.backdropDim,
                min: 0.15,
                max: 0.85,
                accent: tokens.accent,
                onChanged: prefsNotifier.setBackdropDim,
              ),
              _SettingSlider(
                label: '全局毛玻璃模糊强度',
                valueLabel: prefs.glassBlur.toStringAsFixed(0),
                value: prefs.glassBlur,
                min: 4.0,
                max: 28.0,
                accent: tokens.accent,
                onChanged: prefsNotifier.setGlassBlur,
              ),
            ],
          ),

          const SizedBox(height: 16),

          // 3. 账号与安全管理
          _SettingsGroupCard(
            title: '账号与安全',
            blur: prefs.glassBlur,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(Icons.badge_outlined, color: tokens.accent),
                title: Text(
                  '编辑旅人名片与 {{user}} 人设',
                  style: TextStyle(fontSize: 14, color: tokens.primaryText),
                ),
                subtitle: Text(
                  user?.nickname ?? '旅人',
                  style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: tokens.secondaryText,
                ),
                onTap: () => showUserProfileSheet(context),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: Icon(Icons.lock_reset_rounded, color: tokens.accent),
                title: Text(
                  '修改登录密码',
                  style: TextStyle(fontSize: 14, color: tokens.primaryText),
                ),
                trailing: Icon(
                  Icons.chevron_right_rounded,
                  color: tokens.secondaryText,
                ),
                onTap: () => showChangePasswordSheet(context),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                leading: const Icon(
                  Icons.logout_rounded,
                  color: Colors.redAccent,
                ),
                title: const Text(
                  '退出当前账号',
                  style: TextStyle(fontSize: 14, color: Colors.redAccent),
                ),
                onTap: () => ref.read(authControllerProvider.notifier).logout(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _SettingsGroupCard extends StatelessWidget {
  const _SettingsGroupCard({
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
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: tokens.secondaryText,
              letterSpacing: 0.3,
            ),
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }
}

class _SettingSlider extends StatelessWidget {
  const _SettingSlider({
    required this.label,
    required this.valueLabel,
    required this.value,
    required this.min,
    required this.max,
    required this.accent,
    required this.onChanged,
  });

  final String label;
  final String valueLabel;
  final double value;
  final double min;
  final double max;
  final Color accent;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Column(
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              label,
              style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
            ),
            Text(
              valueLabel,
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
          ],
        ),
        Slider(
          value: value,
          min: min,
          max: max,
          activeColor: accent,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
