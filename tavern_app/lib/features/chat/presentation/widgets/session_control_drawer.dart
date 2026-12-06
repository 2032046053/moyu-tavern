import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../characters/domain/character.dart';
import '../chat_controller.dart';

/// 右侧边缘呼出的毛玻璃「当前会话控制抽屉」
/// 无需退出聊天即可实时调整：视觉风格、立绘遮罩、毛玻璃强度、阅读模式、字号、世界书开关与温度
class SessionControlDrawer extends ConsumerWidget {
  const SessionControlDrawer({
    super.key,
    required this.character,
  });

  final CharacterCardModel character;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final prefsNotifier = ref.read(uiPreferencesProvider.notifier);
    final session = ref.watch(chatSessionProvider(character.id));
    final sessionNotifier = ref.read(chatSessionProvider(character.id).notifier);

    final tokenRatio =
        (session.contextTokensUsed / session.contextTokensLimit).clamp(0.0, 1.0);

    return Drawer(
      width: MediaQuery.sizeOf(context).width * 0.82,
      backgroundColor: Colors.transparent,
      elevation: 0,
      child: GlassSurface(
        blur: prefs.glassBlur + 6,
        color: tokens.surfaceElevated.withOpacityCompat(0.92),
        borderRadius: const BorderRadius.only(
          topLeft: Radius.circular(26),
          bottomLeft: Radius.circular(26),
        ),
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(18, 16, 18, 28),
            children: [
              // 顶部角色概要
              Row(
                children: [
                  CircleAvatar(
                    radius: 20,
                    backgroundColor: character.accentColor.withOpacityCompat(0.24),
                    child: Text(
                      character.name.characters.first,
                      style: TextStyle(
                        color: character.accentColor,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          character.name,
                          style: TextStyle(
                            fontSize: 16.5,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        Text(
                          character.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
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

              const SizedBox(height: 20),

              // 1. 风格偏好切换
              const _SectionTitle(title: '视觉风格偏好'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: TavernThemePreset.values.map((preset) {
                  final selected = prefs.preset == preset;
                  return ChoiceChip(
                    label: Text(preset.label),
                    selected: selected,
                    onSelected: (_) => prefsNotifier.setPreset(preset),
                    selectedColor: character.accentColor.withOpacityCompat(0.28),
                    labelStyle: TextStyle(
                      fontSize: 12.5,
                      color: selected ? tokens.primaryText : tokens.secondaryText,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    ),
                  );
                }).toList(),
              ),

              const SizedBox(height: 16),

              // 2. 阅读排版模式
              const _SectionTitle(title: '阅读排版模式'),
              const SizedBox(height: 8),
              SegmentedButton<ReadingMode>(
                segments: const [
                  ButtonSegment(
                    value: ReadingMode.immersive,
                    label: Text('沉浸小说'),
                    icon: Icon(Icons.auto_stories_outlined, size: 16),
                  ),
                  ButtonSegment(
                    value: ReadingMode.bubble,
                    label: Text('气泡聊天'),
                    icon: Icon(Icons.chat_bubble_outline_rounded, size: 16),
                  ),
                ],
                selected: {prefs.readingMode},
                onSelectionChanged: (set) =>
                    prefsNotifier.setReadingMode(set.first),
              ),

              const SizedBox(height: 16),

              // 3. 细节微调滑块
              _SliderRow(
                label: '正文字号',
                valueText: prefs.fontSize.toStringAsFixed(1),
                value: prefs.fontSize,
                min: 13.0,
                max: 21.0,
                accentColor: character.accentColor,
                onChanged: prefsNotifier.setFontSize,
              ),
              if (tokens.usePortraitBackdrop) ...[
                _SliderRow(
                  label: '立绘遮罩压暗',
                  valueText: '${(prefs.backdropDim * 100).round()}%',
                  value: prefs.backdropDim,
                  min: 0.15,
                  max: 0.85,
                  accentColor: character.accentColor,
                  onChanged: prefsNotifier.setBackdropDim,
                ),
                _SliderRow(
                  label: '毛玻璃模糊度',
                  valueText: prefs.glassBlur.toStringAsFixed(0),
                  value: prefs.glassBlur,
                  min: 4.0,
                  max: 28.0,
                  accentColor: character.accentColor,
                  onChanged: prefsNotifier.setGlassBlur,
                ),
              ],

              const Divider(height: 28),

              // 4. 当前上下文 Token 占用（Mock）
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const _SectionTitle(title: '上下文预算 (Mock)'),
                  Text(
                    '${session.contextTokensUsed} / ${session.contextTokensLimit}',
                    style: TextStyle(
                      fontSize: 11.5,
                      color: tokens.secondaryText,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: LinearProgressIndicator(
                  value: tokenRatio,
                  minHeight: 6,
                  backgroundColor: tokens.glassBorder,
                  valueColor: AlwaysStoppedAnimation<Color>(character.accentColor),
                ),
              ),

              const SizedBox(height: 14),

              // 5. 采样温度
              _SliderRow(
                label: '生成温度 (Temperature)',
                valueText: session.temperature.toStringAsFixed(2),
                value: session.temperature,
                min: 0.1,
                max: 1.5,
                accentColor: character.accentColor,
                onChanged: sessionNotifier.setTemperature,
              ),

              const Divider(height: 28),

              // 6. 世界书快捷开关
              const _SectionTitle(title: '当前会话世界书'),
              const SizedBox(height: 8),
              ...session.lorebooks.map(
                (entry) => SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  activeThumbColor: character.accentColor,
                  title: Text(
                    entry.title,
                    style: TextStyle(
                      fontSize: 13.5,
                      color: tokens.primaryText,
                    ),
                  ),
                  subtitle: Text(
                    entry.keywords,
                    style: TextStyle(
                      fontSize: 11.5,
                      color: tokens.secondaryText,
                    ),
                  ),
                  value: entry.enabled,
                  onChanged: (_) => sessionNotifier.toggleLorebook(entry.id),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.title});

  final String title;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Text(
      title,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w600,
        color: tokens.secondaryText,
        letterSpacing: 0.3,
      ),
    );
  }
}

class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.accentColor,
    required this.onChanged,
  });

  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final Color accentColor;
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
              style: TextStyle(fontSize: 13, color: tokens.primaryText),
            ),
            Text(
              valueText,
              style: TextStyle(
                fontSize: 12,
                color: tokens.secondaryText,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            activeTrackColor: accentColor,
            thumbColor: accentColor,
            overlayColor: accentColor.withOpacityCompat(0.16),
            trackHeight: 3,
          ),
          child: Slider(
            value: value,
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
      ],
    );
  }
}
