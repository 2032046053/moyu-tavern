import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/platform/ios_pwa_helper.dart';
import '../../core/theme/tavern_theme.dart';

/// 仅在 iOS Safari / 浏览器（非主屏幕全屏模式）中显示的轻量化安装引导横幅
class IosPwaInstallBanner extends StatefulWidget {
  const IosPwaInstallBanner({super.key});

  @override
  State<IosPwaInstallBanner> createState() => _IosPwaInstallBannerState();
}

class _IosPwaInstallBannerState extends State<IosPwaInstallBanner> {
  static const _kDismissedKey = 'moyu_ios_pwa_banner_dismissed';
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    if (shouldShowIosInstallPrompt) {
      _checkDismissed();
    }
  }

  Future<void> _checkDismissed() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final dismissed = sp.getBool(_kDismissedKey) ?? false;
      if (!dismissed && mounted) {
        setState(() => _visible = true);
      }
    } catch (_) {
      if (mounted) {
        setState(() => _visible = true);
      }
    }
  }

  Future<void> _dismiss() async {
    setState(() => _visible = false);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setBool(_kDismissedKey, true);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.shrink();
    final tokens = context.tavernTokens;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      child: Material(
        color: tokens.surfaceElevated.withOpacityCompat(0.92),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: tokens.accent.withOpacityCompat(0.42),
            width: 1,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => showIosPwaInstallGuideSheet(context),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 9, 6, 9),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: tokens.accent.withOpacityCompat(0.14),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Icon(
                    Icons.ios_share_rounded,
                    size: 16,
                    color: tokens.accent,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '添加到 iPhone 桌面，解锁全屏 APP 体验',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      Text(
                        '点击查看 3 步安装指南（免签名 · 永不过期 · 自动更新）',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: '暂不提示',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.close_rounded,
                    size: 17,
                    color: tokens.secondaryText,
                  ),
                  onPressed: _dismiss,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 打开「添加到 iPhone / iPad 主屏幕」三步图文引导弹窗
Future<void> showIosPwaInstallGuideSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheetCtx) {
      final tokens = sheetCtx.tavernTokens;
      return Container(
        decoration: BoxDecoration(
          color: tokens.surfaceElevated,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border.all(color: tokens.glassBorder),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 22),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: tokens.secondaryText.withOpacityCompat(0.32),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Icon(
                      Icons.phone_iphone_rounded,
                      size: 21,
                      color: tokens.accent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '安装「墨屿酒馆」到 iPhone 桌面',
                        style: TextStyle(
                          fontSize: 16.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.pop(sheetCtx),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  '使用 Safari 添加到主屏幕后，桌面会生成带专属图标的独立应用，全屏无地址栏、免证书签名、永不掉签。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: tokens.secondaryText,
                  ),
                ),
                const SizedBox(height: 14),
                const _InstallStepTile(
                  step: '1',
                  icon: Icons.ios_share_rounded,
                  title: '点击 Safari 底部「分享」图标',
                  desc: '若在微信 / QQ 内打开，请先点右上角「···」选择「在默认浏览器中打开」。',
                ),
                const SizedBox(height: 10),
                const _InstallStepTile(
                  step: '2',
                  icon: Icons.add_box_outlined,
                  title: '下滑菜单并选择「添加到主屏幕」',
                  desc: '系统会自动识别应用名称「墨屿酒馆」与专属高清 APP 图标。',
                ),
                const SizedBox(height: 10),
                const _InstallStepTile(
                  step: '3',
                  icon: Icons.check_circle_outline_rounded,
                  title: '点击右上角「添加」即可完成',
                  desc: '回到 iPhone 桌面点击「墨屿酒馆」图标，即可像原生 APP 一样全屏沉浸畅聊！',
                ),
                const SizedBox(height: 16),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent,
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: () => Navigator.pop(sheetCtx),
                  child: const Text(
                    '我知道了',
                    style: TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _InstallStepTile extends StatelessWidget {
  const _InstallStepTile({
    required this.step,
    required this.icon,
    required this.title,
    required this.desc,
  });

  final String step;
  final IconData icon;
  final String title;
  final String desc;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: tokens.surfaceGlass,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: tokens.accent.withOpacityCompat(0.15),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(icon, size: 16, color: tokens.accent),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '第 $step 步 · $title',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                    color: tokens.primaryText,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  desc,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.45,
                    color: tokens.secondaryText,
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
