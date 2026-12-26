import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../../core/audio/character_tts_service.dart';
import '../../../../core/layout/tavern_responsive.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../../characters/data/mock_character_repository.dart';
import '../../../characters/domain/character.dart';
import 'tts_voice_library_picker.dart';

bool _isInWidgetTestEnv() =>
    WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

/// 嵌于每条 AI 剧情回复气泡中的「情感有声演绎胶囊」
/// - 静止态：轻盈玻璃胶囊「演绎台词」
/// - 导演合成中：微脉冲提示「配音中…」
/// - 正在表演中：实时跳动声波柱 + 情绪导演徽章（如 `✨ 戏谑轻笑` / `💕 羞怯轻语`）+ 点击即停
class CharacterVoicePlayPill extends StatefulWidget {
  const CharacterVoicePlayPill({
    super.key,
    required this.accentColor,
    required this.isLoading,
    required this.isPlaying,
    required this.emotionLabel,
    required this.onTap,
    this.compact = false,
  });

  final Color accentColor;
  final bool isLoading;
  final bool isPlaying;
  final String emotionLabel;
  final VoidCallback onTap;
  final bool compact;

  @override
  State<CharacterVoicePlayPill> createState() => _CharacterVoicePlayPillState();
}

class _CharacterVoicePlayPillState extends State<CharacterVoicePlayPill>
    with SingleTickerProviderStateMixin {
  late final AnimationController _waveCtrl;

  @override
  void initState() {
    super.initState();
    _waveCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 850),
    );
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant CharacterVoicePlayPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.isPlaying != widget.isPlaying) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    if (widget.isPlaying && !_isInWidgetTestEnv()) {
      _waveCtrl.repeat(reverse: true);
    } else {
      _waveCtrl.stop();
      _waveCtrl.value = 0.5;
    }
  }

  @override
  void dispose() {
    _waveCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final active = widget.isPlaying || widget.isLoading;
    final labelText = widget.isLoading
        ? '配音中…'
        : widget.isPlaying
            ? (widget.emotionLabel.isNotEmpty ? widget.emotionLabel : '演绎中')
            : (widget.compact ? '念台词' : '演绎台词');

    return Tooltip(
      message: widget.isPlaying
          ? '点击停止角色配音'
          : (widget.isLoading ? '正在结合剧情情绪导演配音…' : '由角色富有感情地念出这段台词'),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(999),
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            padding: EdgeInsets.symmetric(
              horizontal: widget.compact ? 8 : 9.5,
              vertical: widget.compact ? 3.5 : 4,
            ),
            decoration: BoxDecoration(
              gradient: active
                  ? LinearGradient(
                      colors: [
                        widget.accentColor.withOpacityCompat(0.26),
                        tokens.secondaryAccent.withOpacityCompat(0.16),
                      ],
                    )
                  : null,
              color: active
                  ? null
                  : tokens.surfaceGlass.withOpacityCompat(
                      tokens.isDark ? 0.55 : 0.72,
                    ),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: active
                    ? widget.accentColor.withOpacityCompat(0.62)
                    : tokens.glassBorder.withOpacityCompat(0.8),
                width: active ? 1.15 : 0.9,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.isLoading)
                  SizedBox(
                    width: 11.5,
                    height: 11.5,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.7,
                      color: widget.accentColor,
                    ),
                  )
                else if (widget.isPlaying)
                  RepaintBoundary(
                    child: AnimatedBuilder(
                      animation: _waveCtrl,
                      builder: (_, __) {
                        final t = _waveCtrl.value;
                        return Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            _waveBar(4 + 7 * t, widget.accentColor),
                            const SizedBox(width: 1.8),
                            _waveBar(11 - 6 * t, widget.accentColor),
                            const SizedBox(width: 1.8),
                            _waveBar(5 + 6 * (1 - t), widget.accentColor),
                          ],
                        );
                      },
                    ),
                  )
                else
                  Icon(
                    Icons.volume_up_rounded,
                    size: 13.5,
                    color: widget.accentColor,
                  ),
                const SizedBox(width: 5),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 136),
                  child: Text(
                    labelText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: isDesktopTavernLayout(context) ? 12.4 : 11.4,
                      fontWeight: active ? FontWeight.w700 : FontWeight.w600,
                      color: active ? widget.accentColor : tokens.secondaryText,
                    ),
                  ),
                ),
                if (widget.isPlaying) ...[
                  const SizedBox(width: 4),
                  Icon(
                    Icons.stop_circle_outlined,
                    size: 13,
                    color: widget.accentColor,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _waveBar(double h, Color color) {
    return Container(
      width: 2.2,
      height: h.clamp(3.0, 12.0),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(999),
      ),
    );
  }
}

/// 打开「角色声线与情感演播工坊」自适应弹窗（桌面居中琉璃窗 / 手机底部抽屉）
Future<void> showCharacterVoiceStudioSheet(
  BuildContext context,
  WidgetRef ref, {
  required CharacterCardModel character,
}) {
  ref.read(characterVoiceProvider.notifier).refreshEngineStatus();
  return showTavernAdaptiveModal<void>(
    context: context,
    desktopMaxWidth: 580,
    desktopMaxHeightFactor: 0.88,
    builder: (_) => _CharacterVoiceStudioSheet(character: character),
  );
}

class _CharacterVoiceStudioSheet extends ConsumerStatefulWidget {
  const _CharacterVoiceStudioSheet({required this.character});

  final CharacterCardModel character;

  @override
  ConsumerState<_CharacterVoiceStudioSheet> createState() =>
      _CharacterVoiceStudioSheetState();
}

class _CharacterVoiceStudioSheetState
    extends ConsumerState<_CharacterVoiceStudioSheet> {
  late String _selectedPresetId;
  late String _selectedTravelerPresetId;
  late double _speed;
  late VoiceReadMode _readMode;
  late final TextEditingController _actingStyleCtrl;
  late final TextEditingController _customVoiceIdCtrl;
  String _editingRole = 'character'; // 'character' | 'traveler'
  String _genderFilter = 'all'; // 'all' | 'female' | 'male'
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final eff = widget.character.effectiveVoiceConfig;
    _selectedPresetId = eff.voicePresetId;
    final charPreset = VoicePresetOption.byId(_selectedPresetId);
    _selectedTravelerPresetId = eff.travelerVoicePresetId.isNotEmpty
        ? eff.travelerVoicePresetId
        : (charPreset.gender == 'male' ? 'gentle_healer' : 'sunny_boy_male');
    _speed = eff.speed;
    _readMode = ref.read(characterVoiceProvider).preferredReadMode;
    _actingStyleCtrl = TextEditingController(text: eff.actingStyle);
    _customVoiceIdCtrl = TextEditingController(text: eff.customVoiceId);
  }

  String get _activeRolePresetId =>
      _editingRole == 'traveler' ? _selectedTravelerPresetId : _selectedPresetId;

  void _setActiveRolePresetId(String id) {
    if (_editingRole == 'traveler') {
      _selectedTravelerPresetId = id;
    } else {
      _selectedPresetId = id;
    }
  }

  @override
  void dispose() {
    _actingStyleCtrl.dispose();
    _customVoiceIdCtrl.dispose();
    super.dispose();
  }

  CharacterVoiceConfig _buildCurrentConfig() => CharacterVoiceConfig(
        voicePresetId: _selectedPresetId,
        travelerVoicePresetId: _selectedTravelerPresetId,
        customVoiceId: _customVoiceIdCtrl.text.trim(),
        actingStyle: _actingStyleCtrl.text.trim(),
        readMode: _readMode,
        speed: _speed,
      );

  Future<void> _saveBinding() async {
    if (_saving) return;
    setState(() => _saving = true);
    final cfg = _buildCurrentConfig();
    final voiceCtrl = ref.read(characterVoiceProvider.notifier);
    await voiceCtrl.setPreferredReadMode(_readMode);
    final err = await voiceCtrl.saveCharacterVoice(
      characterId: widget.character.id,
      voiceConfig: cfg,
    );
    ref
        .read(characterListProvider.notifier)
        .updateCharacterVoiceLocal(widget.character.id, cfg);
    if (!mounted) return;
    setState(() => _saving = false);
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return;
    }
    Navigator.of(context).pop();
    final customId = cfg.customVoiceId.trim();
    final charDesc = customId.isNotEmpty
        ? '外部自定义音色「$customId」'
        : '角色「${VoicePresetOption.byId(_selectedPresetId).label}」';
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已保存声线：$charDesc | 旅人「${VoicePresetOption.byId(_selectedTravelerPresetId).label}」',
        ),
      ),
    );
  }

  Future<void> _auditionCurrent({
    String? overridePresetId,
    bool forcePresetOnly = false,
  }) async {
    final targetPreset = overridePresetId ?? _activeRolePresetId;
    final useCustomId =
        !forcePresetOnly && _editingRole != 'traveler'
            ? _customVoiceIdCtrl.text.trim()
            : '';
    final cfg = _buildCurrentConfig().copyWith(
      voicePresetId: targetPreset,
      customVoiceId: useCustomId,
      actingStyle: _editingRole == 'traveler' ? '' : _actingStyleCtrl.text.trim(),
    );
    final err = await ref.read(characterVoiceProvider.notifier).auditionVoice(
          voiceConfig: cfg,
        );
    if (!mounted) return;
    if (err != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(err)));
      return;
    }
    final latest = ref.read(characterVoiceProvider);
    if (latest.lastNotice.isNotEmpty) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            duration: const Duration(seconds: 6),
            behavior: SnackBarBehavior.floating,
            content: Text(latest.lastNotice),
          ),
        );
    }
  }

  Future<void> _openVoiceLibraryPicker(
    CharacterVoicePlaybackState voiceState,
  ) async {
    final activeSaved = voiceState.activeSavedTtsModel;
    final picked = await showTtsVoiceLibrarySheet(
      context,
      ref,
      provider: voiceState.activeEngineProvider,
      model: voiceState.activeEngineModel,
      baseUrl: activeSaved?.baseUrl ?? voiceState.userTtsConfig.baseUrl,
      savedModelId: activeSaved?.id,
      initialVoiceId: _customVoiceIdCtrl.text.trim(),
      title: '为「${widget.character.name}」从音源库选音色',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _customVoiceIdCtrl.text = picked;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isDesktop = isTabletOrDesktopLayout(context);
    final voiceState = ref.watch(characterVoiceProvider);
    final voiceCtrl = ref.read(characterVoiceProvider.notifier);
    final presets = voiceState.presets.where((p) {
      if (_genderFilter == 'female') return p.gender == 'female';
      if (_genderFilter == 'male') return p.gender == 'male';
      return true;
    }).toList();

    return Container(
      key: const Key('character_voice_studio_sheet'),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * (isDesktop ? 0.86 : 0.88),
      ),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated,
        borderRadius: isDesktop
            ? BorderRadius.circular(24)
            : const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border.all(
          color: tokens.accent.withOpacityCompat(isDesktop ? 0.34 : 0.16),
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: SafeArea(
          top: false,
          bottom: !isDesktop,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!isDesktop)
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    margin: const EdgeInsets.only(top: 10, bottom: 4),
                    decoration: BoxDecoration(
                      color: tokens.secondaryText.withOpacityCompat(0.32),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
              // 顶部标题栏
              Padding(
                padding: EdgeInsets.fromLTRB(
                  20,
                  isDesktop ? 16 : 10,
                  12,
                  10,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 34,
                      height: 34,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            tokens.accent.withOpacityCompat(0.24),
                            tokens.secondaryAccent.withOpacityCompat(0.16),
                          ],
                        ),
                        borderRadius: BorderRadius.circular(11),
                      ),
                      child: Icon(
                        Icons.record_voice_over_rounded,
                        size: 19,
                        color: tokens.accent,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '为「${widget.character.name}」配置情感配音',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            '当前引擎：${voiceState.activeEngineDisplayName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.6,
                              color: tokens.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      onPressed: () => Navigator.of(context).pop(),
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: tokens.glassBorder),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                  children: [
                    if (voiceState.lastNotice.isNotEmpty) ...[
                      Container(
                        key: const Key('voice_studio_fallback_notice_banner'),
                        padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF59E0B).withOpacityCompat(
                            tokens.isDark ? 0.16 : 0.12,
                          ),
                          borderRadius: BorderRadius.circular(13),
                          border: Border.all(
                            color: const Color(0xFFF59E0B).withOpacityCompat(0.55),
                          ),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Padding(
                              padding: EdgeInsets.only(top: 1),
                              child: Icon(
                                Icons.warning_amber_rounded,
                                size: 17,
                                color: Color(0xFFF59E0B),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                voiceState.lastNotice,
                                style: TextStyle(
                                  fontSize: 12.1,
                                  height: 1.4,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (_customVoiceIdCtrl.text.trim().isNotEmpty) ...[
                      Container(
                        key: const Key('voice_studio_custom_override_banner'),
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                        decoration: BoxDecoration(
                          color: tokens.accent.withOpacityCompat(
                            tokens.isDark ? 0.14 : 0.09,
                          ),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: tokens.accent.withOpacityCompat(0.42),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.graphic_eq_rounded,
                              size: 16,
                              color: tokens.accent,
                            ),
                            const SizedBox(width: 7),
                            Expanded(
                              child: Text(
                                '已启用外部自定义音色「${_customVoiceIdCtrl.text.trim()}」，播放与试听将优先使用此音色（下方声线原型仅作语速与失败回退参考）',
                                style: TextStyle(
                                  fontSize: 11.9,
                                  height: 1.35,
                                  fontWeight: FontWeight.w600,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    // 0. 已配置的 TTS 发声引擎快捷切换条（有保存模型或官方兜底时显示，无需跳出聊天室）
                    if (voiceState.savedTtsModels.isNotEmpty ||
                        voiceState.builtinTtsModels.length > 1) ...[
                      Container(
                        padding: const EdgeInsets.fromLTRB(12, 9, 12, 10),
                        decoration: BoxDecoration(
                          color: tokens.surfaceGlass.withOpacityCompat(
                            tokens.isDark ? 0.50 : 0.72,
                          ),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: tokens.glassBorder),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.swap_horiz_rounded,
                                  size: 15,
                                  color: tokens.accent,
                                ),
                                const SizedBox(width: 5),
                                Text(
                                  '快捷切换发声模型引擎',
                                  style: TextStyle(
                                    fontSize: 12.2,
                                    fontWeight: FontWeight.w700,
                                    color: tokens.primaryText,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final b in voiceState.builtinTtsModels) ...[
                                    ChoiceChip(
                                      key: Key('voice_studio_engine_builtin_${b.target}'),
                                      label: Text(
                                        b.target == 'edge' ? '微软免费兜底' : '官方全局引擎',
                                        style: const TextStyle(fontSize: 11.6),
                                      ),
                                      selected: b.isActive,
                                      visualDensity: VisualDensity.compact,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      selectedColor:
                                          tokens.accent.withOpacityCompat(0.22),
                                      onSelected: (_) => voiceCtrl
                                          .useBuiltinTtsModel(target: b.target),
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                  for (final m in voiceState.enabledSavedTtsModels) ...[
                                    ChoiceChip(
                                      key: Key('voice_studio_engine_${m.id}'),
                                      label: Text(
                                        m.label.length > 22
                                            ? '${m.label.substring(0, 22)}…'
                                            : m.label,
                                        style: const TextStyle(fontSize: 11.6),
                                      ),
                                      selected: m.isActive ||
                                          voiceState.activeTtsModelId == m.id,
                                      visualDensity: VisualDensity.compact,
                                      materialTapTargetSize:
                                          MaterialTapTargetSize.shrinkWrap,
                                      selectedColor:
                                          tokens.accent.withOpacityCompat(0.22),
                                      onSelected: (_) => voiceCtrl
                                          .updateSavedTtsModel(
                                        m.id,
                                        activate: true,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],

                    // 1. 自动朗读开关 + 朗读范围（用 Material 承载背景，避免遮盖 SwitchListTile 水波纹）
                    Material(
                      color: tokens.surfaceGlass.withOpacityCompat(
                        tokens.isDark ? 0.55 : 0.72,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                        side: BorderSide(color: tokens.glassBorder),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SwitchListTile.adaptive(
                              contentPadding: EdgeInsets.zero,
                              dense: true,
                              activeThumbColor: tokens.accent,
                              title: Text(
                                '剧情写完后自动朗读台词（Galgame 配音模式）',
                                style: TextStyle(
                                  fontSize: 13.2,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                              subtitle: Text(
                                '开启后每当角色回复完毕，自动结合动作神态情绪念出她的台词',
                                style: TextStyle(
                                  fontSize: 12.2,
                                  color: tokens.secondaryText,
                                ),
                              ),
                              value: voiceState.autoSpeakReplies,
                              onChanged: (v) => voiceCtrl.setAutoSpeakReplies(v),
                            ),
                            const SizedBox(height: 6),
                            SegmentedButton<VoiceReadMode>(
                              showSelectedIcon: false,
                              style: const ButtonStyle(
                                visualDensity: VisualDensity.compact,
                                padding: WidgetStatePropertyAll(
                                  EdgeInsets.symmetric(horizontal: 6),
                                ),
                              ),
                              segments: const [
                                ButtonSegment(
                                  value: VoiceReadMode.dialogueOnly,
                                  label: Text(
                                    '仅演角色台词（推荐）',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 12.6),
                                  ),
                                  icon: Icon(Icons.chat_rounded, size: 14),
                                ),
                                ButtonSegment(
                                  value: VoiceReadMode.fullStory,
                                  label: Text(
                                    '旁白 + 台词完整演绎',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 12.6),
                                  ),
                                  icon: Icon(Icons.auto_stories_rounded, size: 14),
                                ),
                              ],
                              selected: {_readMode},
                              onSelectionChanged: (s) =>
                                  setState(() => _readMode = s.first),
                            ),
                          ],
                        ),
                      ),
                    ),

                    const SizedBox(height: 16),

                    // 2. 角色 / 旅人双声线切换 + 10 套精选声线原型
                    SegmentedButton<String>(
                      showSelectedIcon: false,
                      style: const ButtonStyle(
                        visualDensity: VisualDensity.compact,
                        padding: WidgetStatePropertyAll(
                          EdgeInsets.symmetric(horizontal: 8),
                        ),
                      ),
                      segments: [
                        ButtonSegment(
                          value: 'character',
                          label: Text(
                            '角色声线 · ${VoicePresetOption.byId(_selectedPresetId).label}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.2),
                          ),
                          icon: const Icon(Icons.face_3_rounded, size: 15),
                        ),
                        ButtonSegment(
                          value: 'traveler',
                          label: Text(
                            '旅人声线 · ${VoicePresetOption.byId(_selectedTravelerPresetId).label}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 12.2),
                          ),
                          icon: const Icon(Icons.person_rounded, size: 15),
                        ),
                      ],
                      selected: {_editingRole},
                      onSelectionChanged: (s) =>
                          setState(() => _editingRole = s.first),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            _editingRole == 'traveler'
                                ? '选择旅人（你自己）声线（点 ▶ 可试听）'
                                : '选择角色声线原型（点 ▶ 可试听）',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                        ),
                        for (final g in const [
                          ('all', '全部'),
                          ('female', '女声'),
                          ('male', '男声'),
                        ])
                          Padding(
                            padding: const EdgeInsets.only(left: 5),
                            child: ChoiceChip(
                              label: Text(
                                g.$2,
                                style: const TextStyle(fontSize: 12.2),
                              ),
                              selected: _genderFilter == g.$1,
                              visualDensity: VisualDensity.compact,
                              onSelected: (_) =>
                                  setState(() => _genderFilter = g.$1),
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    LayoutBuilder(
                      builder: (ctx, c) {
                        final cols = c.maxWidth >= 460 ? 2 : 1;
                        final cardW =
                            cols == 2 ? (c.maxWidth - 10) / 2 : c.maxWidth;
                        return Wrap(
                          spacing: 10,
                          runSpacing: 9,
                          children: presets.map((p) {
                            final selected = _activeRolePresetId == p.id;
                            final auditionId = '__audition_${p.id}';
                            final isTesting = voiceState.isBusyFor(auditionId);
                            return SizedBox(
                              width: cardW,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(14),
                                onTap: () =>
                                    setState(() => _setActiveRolePresetId(p.id)),
                                child: AnimatedContainer(
                                  duration: const Duration(milliseconds: 160),
                                  padding: const EdgeInsets.fromLTRB(
                                    11,
                                    9,
                                    8,
                                    9,
                                  ),
                                  decoration: BoxDecoration(
                                    color: selected
                                        ? tokens.accent.withOpacityCompat(
                                            tokens.isDark ? 0.20 : 0.12,
                                          )
                                        : tokens.surfaceGlass.withOpacityCompat(
                                            tokens.isDark ? 0.45 : 0.65,
                                          ),
                                    borderRadius: BorderRadius.circular(14),
                                    border: Border.all(
                                      color: selected
                                          ? tokens.accent
                                          : tokens.glassBorder,
                                      width: selected ? 1.5 : 1.0,
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Row(
                                              children: [
                                                Flexible(
                                                  child: Text(
                                                    p.label,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 12.8,
                                                      fontWeight: selected
                                                          ? FontWeight.w800
                                                          : FontWeight.w600,
                                                      color: tokens.primaryText,
                                                    ),
                                                  ),
                                                ),
                                                const SizedBox(width: 5),
                                                Container(
                                                  padding: const EdgeInsets
                                                      .symmetric(
                                                    horizontal: 5,
                                                    vertical: 1,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: tokens.accent
                                                        .withOpacityCompat(
                                                      0.14,
                                                    ),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                      6,
                                                    ),
                                                  ),
                                                  child: Text(
                                                    p.badge,
                                                    style: TextStyle(
                                                      fontSize: 11.0,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: tokens.accent,
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                            const SizedBox(height: 2.5),
                                            Text(
                                              p.description,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 11.6,
                                                height: 1.35,
                                                color: tokens.secondaryText,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 4),
                                      IconButton(
                                        tooltip: isTesting ? '停止试听' : '试听该声线',
                                        visualDensity: VisualDensity.compact,
                                        onPressed: () {
                                          setState(
                                            () => _setActiveRolePresetId(p.id),
                                          );
                                          _auditionCurrent(
                                            overridePresetId: p.id,
                                            forcePresetOnly: true,
                                          );
                                        },
                                        icon: isTesting
                                            ? SizedBox(
                                                width: 16,
                                                height: 16,
                                                child: voiceState
                                                        .isSynthesizingMessage(
                                                      auditionId,
                                                    )
                                                    ? CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                        color: tokens.accent,
                                                      )
                                                    : Icon(
                                                        Icons.stop_circle_rounded,
                                                        size: 20,
                                                        color: tokens.accent,
                                                      ),
                                              )
                                            : Icon(
                                                Icons.play_circle_outline_rounded,
                                                size: 21,
                                                color: tokens.accent,
                                              ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        );
                      },
                    ),

                    const SizedBox(height: 16),

                    // 3. 演戏导演气质、语速与自定义外部音色 ID
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(
                          '台词语速微调',
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: tokens.primaryText,
                          ),
                        ),
                        Text(
                          '${_speed.toStringAsFixed(2)}×',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w800,
                            color: tokens.accent,
                          ),
                        ),
                      ],
                    ),
                    Slider(
                      value: _speed,
                      min: 0.75,
                      max: 1.35,
                      divisions: 12,
                      activeColor: tokens.accent,
                      onChanged: (v) => setState(() => _speed = v),
                    ),
                    const SizedBox(height: 6),
                    TextField(
                      controller: _actingStyleCtrl,
                      maxLines: 2,
                      style: TextStyle(fontSize: 13, color: tokens.primaryText),
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: '专属表演风格指令（选填，情感模型效果极佳）',
                        hintText: '例如：慵懒魅惑带点轻笑尾音、偶有耳语气息感…',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      key: const Key('char_custom_voice_id_field'),
                      controller: _customVoiceIdCtrl,
                      onChanged: (_) => setState(() {}),
                      style: TextStyle(fontSize: 13, color: tokens.primaryText),
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: '外部自定义音色 / Reference ID（选填，可从下方音源库快捷选取）',
                        hintText:
                            '留空自动映射；可填 Fish Audio reference_id、CosyVoice 音色或 Gemini 音色名',
                        suffixIcon: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (_customVoiceIdCtrl.text.trim().isNotEmpty) ...[
                              IconButton(
                                tooltip: '试听该自定义音色',
                                icon: Icon(
                                  Icons.play_circle_outline_rounded,
                                  size: 19,
                                  color: tokens.accent,
                                ),
                                onPressed: () => _auditionCurrent(),
                              ),
                              IconButton(
                                tooltip: '清空自定义音色',
                                icon: const Icon(Icons.clear_rounded, size: 17),
                                onPressed: () =>
                                    setState(() => _customVoiceIdCtrl.clear()),
                              ),
                            ],
                            Tooltip(
                              message: '打开音源库快捷选取',
                              child: IconButton(
                                icon: Icon(
                                  Icons.library_music_rounded,
                                  size: 19,
                                  color: tokens.accent,
                                ),
                                onPressed: () =>
                                    _openVoiceLibraryPicker(voiceState),
                              ),
                            ),
                          ],
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    TtsQuickVoiceStrip(
                      provider: voiceState.activeEngineProvider,
                      model: voiceState.activeEngineModel,
                      baseUrl: voiceState.activeSavedTtsModel?.baseUrl ??
                          voiceState.userTtsConfig.baseUrl,
                      selectedVoiceId: _customVoiceIdCtrl.text.trim(),
                      openLibraryButtonKey:
                          const Key('char_voice_open_library_btn'),
                      onSelected: (voiceId) {
                        setState(() {
                          _customVoiceIdCtrl.text = voiceId;
                        });
                      },
                      onOpenFullLibrary: () =>
                          _openVoiceLibraryPicker(voiceState),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: tokens.glassBorder),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 14),
                child: Row(
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _auditionCurrent(),
                      icon: const Icon(Icons.hearing_rounded, size: 17),
                      label: Text(
                        _customVoiceIdCtrl.text.trim().isNotEmpty &&
                                _editingRole != 'traveler'
                            ? '试听自定义音色'
                            : '试听演出',
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: tokens.accent,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(13),
                          ),
                        ),
                        onPressed: _saving ? null : _saveBinding,
                        icon: const Icon(Icons.check_rounded, size: 18),
                        label: Text(
                          _saving ? '保存中…' : '保存「${widget.character.name}」声线',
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
    );
  }
}
