import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/audio/ambient_sound_service.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../domain/fun_mode_models.dart';

bool _isFocusTestEnv() =>
    WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

/// 伴侣番茄自习室 & 沉浸氛围伴随（路由 `/focus`）：
/// 全屏高清角色立绘陪读/陪加班 + 15/25/45 分钟番茄时钟 + 途中「摸鱼戳一下」角色监督 + 完成打卡夸夸与统计
class FocusStudyRoomScreen extends ConsumerStatefulWidget {
  const FocusStudyRoomScreen({super.key});

  @override
  ConsumerState<FocusStudyRoomScreen> createState() =>
      _FocusStudyRoomScreenState();
}

class _FocusStudyRoomScreenState extends ConsumerState<FocusStudyRoomScreen> {
  String? _selectedCharId;
  int _presetMinutes = 25;
  int _remainingSeconds = 25 * 60;
  bool _running = false;
  String _ambience = 'rain'; // rain | fireplace | ocean | night
  final TextEditingController _taskCtrl = TextEditingController(text: '专注学习 / 写稿');
  Timer? _timer;

  FocusStatsModel _stats = const FocusStatsModel(
    totalMinutes: 0,
    totalSessions: 0,
    records: <FocusRecordModel>[],
  );
  String _companionMessage = '选好时长和今日目标，我就坐在这里安安静静陪着你哦。';
  bool _poking = false;
  bool _completing = false;

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _taskCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadStats() async {
    try {
      final s = await FunModesApiService.instance.fetchFocusStats();
      if (!mounted) return;
      setState(() => _stats = s);
    } catch (_) {
      // 网络波动时保留当前本地统计
    }
  }

  CharacterCardModel _activeCharacter(List<CharacterCardModel> chars) {
    if (_selectedCharId != null) {
      for (final c in chars) {
        if (c.id == _selectedCharId) return c;
      }
    }
    return chars.first;
  }

  void _selectDuration(int mins) {
    _timer?.cancel();
    setState(() {
      _running = false;
      _presetMinutes = mins;
      _remainingSeconds = mins * 60;
    });
  }

  AmbientSoundTrack _trackForAmbience(String key) => switch (key) {
        'rain' => AmbientSoundTrack.rain,
        'fireplace' => AmbientSoundTrack.fireplace,
        'ocean' => AmbientSoundTrack.ocean,
        'night' => AmbientSoundTrack.nightBreeze,
        _ => AmbientSoundTrack.rain,
      };

  void _selectAmbience(String key) {
    setState(() => _ambience = key);
    if (AmbientSoundController.instance.value.isPlaying) {
      unawaited(
        AmbientSoundController.instance.selectTrack(_trackForAmbience(key)),
      );
    }
  }

  void _toggleTimer(CharacterCardModel ch) {
    if (_running) {
      _timer?.cancel();
      setState(() => _running = false);
      return;
    }
    HapticFeedback.lightImpact();
    setState(() {
      _running = true;
      _companionMessage = '计时开始啦～我会乖乖守在旁边，专心做你的事，加油！';
    });
    if (_isFocusTestEnv()) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_remainingSeconds <= 1) {
        _timer?.cancel();
        setState(() {
          _remainingSeconds = 0;
          _running = false;
        });
        final chars = ref.read(characterListProvider);
        final currentChar = chars.isNotEmpty ? _activeCharacter(chars) : ch;
        unawaited(_completeSession(currentChar));
      } else {
        setState(() => _remainingSeconds--);
      }
    });
  }

  Future<void> _poke(CharacterCardModel ch) async {
    if (_poking) return;
    HapticFeedback.selectionClick();
    setState(() => _poking = true);
    final minsLeft = (_remainingSeconds / 60).ceil();
    try {
      final reply = await FunModesApiService.instance.pokeFocusCompanion(
        characterId: ch.id,
        characterName: ch.name,
        remainingMinutes: minsLeft,
        taskTitle: _taskCtrl.text.trim().isEmpty ? '专注任务' : _taskCtrl.text.trim(),
      );
      if (!mounted) return;
      setState(() => _companionMessage = reply);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('互动暂时失败：$e')),
      );
    } finally {
      if (mounted) setState(() => _poking = false);
    }
  }

  Future<void> _completeSession(CharacterCardModel ch) async {
    if (_completing) return;
    _timer?.cancel();
    setState(() {
      _running = false;
      _completing = true;
    });
    try {
      final res = await FunModesApiService.instance.completeFocusSession(
        characterId: ch.id,
        characterName: ch.name,
        durationMinutes: _presetMinutes,
        ambience: _ambience,
        taskTitle: _taskCtrl.text.trim().isEmpty ? '专注陪伴' : _taskCtrl.text.trim(),
      );
      if (!mounted) return;
      setState(() {
        _remainingSeconds = _presetMinutes * 60;
        _companionMessage = res.record.companionPraise;
        _stats = FocusStatsModel(
          totalMinutes: res.totalMinutes,
          totalSessions: res.totalSessions,
          records: [res.record, ..._stats.records],
        );
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('🎉 已完成 $_presetMinutes 分钟专注打卡！累计 ${_stats.totalMinutes} 分钟')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('打卡同步失败，请稍后重试：$e')),
      );
    } finally {
      if (mounted) setState(() => _completing = false);
    }
  }

  String get _clockText {
    final m = (_remainingSeconds ~/ 60).toString().padLeft(2, '0');
    final s = (_remainingSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  List<Color> _ambienceColors() {
    return switch (_ambience) {
      'fireplace' => [
          const Color(0xFF3B1A10).withValues(alpha: 0.72),
          const Color(0xFF140C0A).withValues(alpha: 0.90),
        ],
      'ocean' => [
          const Color(0xFF0B253A).withValues(alpha: 0.72),
          const Color(0xFF07131F).withValues(alpha: 0.90),
        ],
      'night' => [
          const Color(0xFF1A1236).withValues(alpha: 0.72),
          const Color(0xFF0A0A18).withValues(alpha: 0.92),
        ],
      _ => [
          const Color(0xFF0F1B2E).withValues(alpha: 0.70),
          const Color(0xFF090D18).withValues(alpha: 0.92),
        ],
    };
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final chars = ref.watch(characterListProvider);
    if (chars.isEmpty) {
      return Scaffold(
        backgroundColor: tokens.scaffoldBg,
        appBar: AppBar(title: const Text('伴侣番茄自习室')),
        body: const Center(child: Text('请先准备至少一位角色卡')),
      );
    }
    final activeChar = _activeCharacter(chars);
    final accent = activeChar.accentColor;

    return Scaffold(
      backgroundColor: const Color(0xFF090D18),
      body: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(
            child: TavernPortraitImage(
              source: activeChar.portraitAssetOrUrl,
              portraitType: activeChar.portraitType,
              portraitMeta: activeChar.portraitMeta,
              enableVideo: !_isFocusTestEnv(),
              enableAnimation: !_isFocusTestEnv(),
              fit: BoxFit.cover,
              alignment: const Alignment(0, -0.25),
            ),
          ),
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: _ambienceColors(),
                ),
              ),
            ),
          ),
          SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
                  children: [
                    // 固定顶栏
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 16, 4),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: '返回',
                            onPressed: () {
                              if (context.canPop()) {
                                context.pop();
                              } else {
                                context.go('/');
                              }
                            },
                            icon: const Icon(
                              Icons.arrow_back_ios_new_rounded,
                              color: Colors.white,
                            ),
                          ),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '伴侣番茄自习室 · ${activeChar.name}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 16.5,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                Text(
                                  '累计专注 ${_stats.totalMinutes} 分钟 · 完成 ${_stats.totalSessions} 次打卡',
                                  style: TextStyle(
                                    fontSize: 11.8,
                                    color: Colors.white.withValues(alpha: 0.78),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
                        children: [
                    // 选陪读角色
                    SizedBox(
                      height: 38,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        itemCount: chars.length.clamp(0, 12),
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (_, idx) {
                          final c = chars[idx];
                          final sel = c.id == activeChar.id;
                          return ChoiceChip(
                            label: Text(c.name),
                            selected: sel,
                            onSelected: (_) =>
                                setState(() => _selectedCharId = c.id),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 16),

                    // 中央番茄专注大时钟卡片
                    Container(
                      padding: const EdgeInsets.all(20),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.50),
                        borderRadius: BorderRadius.circular(24),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.55),
                          width: 1.3,
                        ),
                      ),
                      child: Column(
                        children: [
                          // 沉浸氛围切换条（与聊天剧场共享离线算法白噪音）
                          ValueListenableBuilder<AmbientSoundState>(
                            valueListenable: AmbientSoundController.instance,
                            builder: (_, ambState, __) => Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              alignment: WrapAlignment.center,
                              children: [
                                for (final amb in const [
                                  ('rain', '🌧️ 雨夜窗棂'),
                                  ('fireplace', '🔥 暖炉壁炉'),
                                  ('ocean', '🌊 深夜海浪'),
                                  ('night', '🌙 静谧星夜'),
                                ])
                                  ChoiceChip(
                                    label: Text(amb.$2),
                                    selected: _ambience == amb.$1,
                                    onSelected: (_) => _selectAmbience(amb.$1),
                                  ),
                                ActionChip(
                                  key: const Key('focus_ambient_audio_toggle'),
                                  avatar: Icon(
                                    ambState.isPlaying
                                        ? Icons.volume_up_rounded
                                        : Icons.volume_off_rounded,
                                    size: 16,
                                    color: ambState.isPlaying
                                        ? accent
                                        : Colors.white70,
                                  ),
                                  label: Text(
                                    ambState.isPlaying ? '白噪音播放中' : '开启白噪音',
                                  ),
                                  onPressed: () {
                                    if (ambState.isPlaying) {
                                      unawaited(
                                        AmbientSoundController.instance.stop(),
                                      );
                                    } else {
                                      unawaited(
                                        AmbientSoundController.instance
                                            .selectTrack(
                                          _trackForAmbience(_ambience),
                                        ),
                                      );
                                    }
                                  },
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 18),
                          Text(
                            _clockText,
                            style: const TextStyle(
                              fontSize: 54,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 3,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            alignment: WrapAlignment.center,
                            children: [
                              for (final m in const [15, 25, 45])
                                ChoiceChip(
                                  label: Text('$m 分钟'),
                                  selected: _presetMinutes == m,
                                  onSelected: (_) => _selectDuration(m),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _taskCtrl,
                            style: const TextStyle(color: Colors.white, fontSize: 13.5),
                            decoration: InputDecoration(
                              hintText: '输入本轮专注目标…',
                              hintStyle: TextStyle(
                                color: Colors.white.withValues(alpha: 0.55),
                              ),
                              isDense: true,
                              filled: true,
                              fillColor: Colors.white.withValues(alpha: 0.10),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                                borderSide: BorderSide(
                                  color: Colors.white.withValues(alpha: 0.2),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          Wrap(
                            spacing: 10,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              FilledButton.icon(
                                key: const Key('focus_start_pause_btn'),
                                onPressed: () => _toggleTimer(activeChar),
                                style: FilledButton.styleFrom(
                                  backgroundColor: accent,
                                  foregroundColor: Colors.white,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                    vertical: 11,
                                  ),
                                ),
                                icon: Icon(
                                  _running
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                ),
                                label: Text(_running ? '暂停计时' : '开始专注'),
                              ),
                              OutlinedButton.icon(
                                key: const Key('focus_poke_btn'),
                                onPressed: _poking ? null : () => _poke(activeChar),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: Colors.white,
                                  side: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.4),
                                  ),
                                ),
                                icon: const Icon(Icons.touch_app_rounded, size: 17),
                                label: Text(_poking ? '回应中…' : '👀 摸鱼戳一下'),
                              ),
                              OutlinedButton.icon(
                                key: const Key('focus_complete_now_btn'),
                                onPressed: _completing
                                    ? null
                                    : () => _completeSession(activeChar),
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: const Color(0xFF34D399),
                                  side: const BorderSide(
                                    color: Color(0xFF34D399),
                                  ),
                                ),
                                icon: const Icon(Icons.check_circle_outline_rounded, size: 17),
                                label: const Text('提前完成打卡'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),

                    // 伴侣实时陪读台词气泡
                    Container(
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.56),
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(
                          color: accent.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('💬', style: TextStyle(fontSize: 20, color: accent)),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '${activeChar.name} 的陪读便签',
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w800,
                                    color: accent,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  _companionMessage,
                                  style: const TextStyle(
                                    fontSize: 13.8,
                                    height: 1.6,
                                    color: Colors.white,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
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
        ],
      ),
    );
  }
}
