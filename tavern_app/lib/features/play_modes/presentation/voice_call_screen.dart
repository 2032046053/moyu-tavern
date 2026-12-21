import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/audio/tts_audio_player.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../companion/presentation/companion_controller.dart';
import '../domain/play_mode_models.dart';

bool _isVoiceCallTestEnv() =>
    WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

class _CallTranscriptLine {
  const _CallTranscriptLine({
    required this.role,
    required this.text,
    this.audioUrl = '',
    this.durationSec = 4,
  });

  final String role; // user | assistant
  final String text;
  final String audioUrl;
  final int durationSec;
}

/// 深夜语音电话 / 连麦陪伴模式（全屏动态立绘 + 呼吸声波 + 口语化回复 + 自动语音连播 + 挂断自动生成私聊通话卡片）
class VoiceCallScreen extends ConsumerStatefulWidget {
  const VoiceCallScreen({
    super.key,
    required this.characterId,
  });

  final String characterId;

  @override
  ConsumerState<VoiceCallScreen> createState() => _VoiceCallScreenState();
}

class _VoiceCallScreenState extends ConsumerState<VoiceCallScreen>
    with SingleTickerProviderStateMixin {
  final TextEditingController _inputCtrl = TextEditingController();
  final ScrollController _transcriptScroll = ScrollController();
  final List<_CallTranscriptLine> _lines = <_CallTranscriptLine>[];

  late final AnimationController _waveCtrl;
  Timer? _clockTimer;
  int _elapsedSec = 0;
  bool _sending = false;
  bool _speaking = false;
  bool _ending = false;
  bool _showSubtitles = true;
  bool _autoPlayVoice = true;

  static const List<String> _quickPhrases = [
    '刚忙完，有点想听你声音',
    '睡不着，陪我随便聊会儿',
    '讲个温柔的睡前小故事吧',
    '今天有点累，求安慰一下',
  ];

  @override
  void initState() {
    super.initState();
    _waveCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1600),
    );
    if (!_isVoiceCallTestEnv()) {
      _waveCtrl.repeat(reverse: true);
      _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) return;
        setState(() => _elapsedSec++);
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final ch = _resolveCharacter();
      setState(() {
        _lines.add(
          _CallTranscriptLine(
            role: 'assistant',
            text: '喂，接通啦～听得到我吗？今晚随时可以跟我说说话，我一直在线听着呢。',
          ),
        );
      });
      if (ch != null) {
        // 保持界面立绘和称呼已就绪
      }
    });
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _waveCtrl.dispose();
    _inputCtrl.dispose();
    _transcriptScroll.dispose();
    unawaited(TtsAudioPlayer.instance.stop());
    super.dispose();
  }

  CharacterCardModel? _resolveCharacter() {
    final chars = ref.read(characterListProvider);
    for (final c in chars) {
      if (c.id == widget.characterId) return c;
    }
    return chars.isNotEmpty ? chars.first : null;
  }

  String get _formattedClock {
    final mins = (_elapsedSec ~/ 60).toString().padLeft(2, '0');
    final secs = (_elapsedSec % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }

  Future<void> _playAudio(String rawUrl, int durationSec) async {
    final fullUrl = resolvePlayModeAudioUrl(rawUrl);
    if (fullUrl.isEmpty) return;
    setState(() => _speaking = true);
    await TtsAudioPlayer.instance.playUrl(
      url: fullUrl,
      fallbackDurationSec: durationSec,
      onCompleted: () {
        if (!mounted) return;
        setState(() => _speaking = false);
      },
      onError: (_) {
        if (!mounted) return;
        setState(() => _speaking = false);
      },
    );
  }

  Future<void> _sendLine([String? preset]) async {
    final text = (preset ?? _inputCtrl.text).trim();
    if (text.isEmpty || _sending || _ending) return;
    if (preset == null) _inputCtrl.clear();
    if (_speaking) {
      unawaited(TtsAudioPlayer.instance.stop());
    }

    final ch = _resolveCharacter();
    final history = _lines
        .map((e) => {'role': e.role, 'content': e.text})
        .toList();

    setState(() {
      _lines.add(_CallTranscriptLine(role: 'user', text: text));
      _sending = true;
      _speaking = false;
    });
    _scrollToLatest();

    try {
      final result = await PlayModesApiService.instance.sendVoiceCallTurn(
        characterId: widget.characterId,
        characterName: ch?.name ?? '旅伴',
        userText: text,
        history: history,
        synthesizeAudio: _autoPlayVoice && !_isVoiceCallTestEnv(),
      );
      if (!mounted) return;
      setState(() {
        _lines.add(
          _CallTranscriptLine(
            role: 'assistant',
            text: result.replyText,
            audioUrl: result.audioUrl,
            durationSec: result.durationSec,
          ),
        );
        _sending = false;
      });
      _scrollToLatest();
      if (_autoPlayVoice && result.audioUrl.isNotEmpty) {
        unawaited(_playAudio(result.audioUrl, result.durationSec));
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('信号有点波动：$e')),
      );
    }
  }

  void _scrollToLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_transcriptScroll.hasClients) return;
      _transcriptScroll.animateTo(
        _transcriptScroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _hangUp() async {
    if (_ending) return;
    setState(() => _ending = true);
    await TtsAudioPlayer.instance.stop();

    final transcript = _lines
        .map((e) => {'role': e.role, 'content': e.text})
        .toList();
    String? durLabel;
    try {
      durLabel = await PlayModesApiService.instance.endVoiceCall(
        characterId: widget.characterId,
        durationSec: _elapsedSec < 1 ? 1 : _elapsedSec,
        transcript: transcript,
      );
    } catch (_) {
      // 网络波动时依然允许安全挂断离开通话页
    }

    if (!mounted) return;
    // 刷新伴侣列表与私聊消息缓存，使通话记录卡片立即出现
    unawaited(ref.read(companionDirectoryProvider.notifier).refresh());
    unawaited(
      ref.read(companionChatProvider(widget.characterId).notifier).load(),
    );
    if (durLabel != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('📞 语音通话 $durLabel 已自动记入伴侣私聊与共享记忆')),
      );
    }
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/companion/${widget.characterId}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final ch = _resolveCharacter();
    final accent = ch?.accentColor ?? tokens.accent;
    final name = ch?.name ?? '专属旅伴';
    final title = ch?.title ?? '深夜语音连麦';
    final portraitUrl = ch?.portraitAssetOrUrl;

    return Scaffold(
      backgroundColor: const Color(0xFF0A0D18),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 全屏立绘底图
          Positioned.fill(
            child: TavernPortraitImage(
              source: portraitUrl,
              portraitType: ch?.portraitType,
              portraitMeta: ch?.portraitMeta,
              enableVideo: !_isVoiceCallTestEnv(),
              enableAnimation: !_isVoiceCallTestEnv(),
              fit: BoxFit.cover,
              alignment: const Alignment(0, -0.25),
            ),
          ),
          // 2. 暮夜暗角柔光遮罩（保留立绘清晰轮廓）
          Positioned.fill(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.62),
                    Colors.black.withValues(alpha: 0.25),
                    Colors.black.withValues(alpha: 0.66),
                    const Color(0xFF0A0D18).withValues(alpha: 0.94),
                  ],
                  stops: const [0.0, 0.34, 0.68, 1.0],
                ),
              ),
            ),
          ),
          // 3. 主界面前景
          SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 680),
                child: Column(
                  children: [
                    // 顶部通话状态栏
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                      child: Row(
                        children: [
                          IconButton(
                            tooltip: '挂断并返回',
                            onPressed: _hangUp,
                            icon: const Icon(
                              Icons.keyboard_arrow_down_rounded,
                              color: Colors.white,
                              size: 28,
                            ),
                          ),
                          Expanded(
                            child: Column(
                              children: [
                                Text(
                                  name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 17,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  _sending
                                      ? '对方正在倾听并组织语言…'
                                      : _speaking
                                          ? '🔊 对方正在说话 · $_formattedClock'
                                          : '连麦中 · $_formattedClock · $title',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: Colors.white.withValues(alpha: 0.8),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: _autoPlayVoice ? '关闭自动语音播报' : '开启自动语音播报',
                            onPressed: () {
                              setState(() => _autoPlayVoice = !_autoPlayVoice);
                              if (!_autoPlayVoice) {
                                unawaited(TtsAudioPlayer.instance.stop());
                                setState(() => _speaking = false);
                              }
                            },
                            icon: Icon(
                              _autoPlayVoice
                                  ? Icons.volume_up_rounded
                                  : Icons.volume_off_rounded,
                              color: _autoPlayVoice ? accent : Colors.white60,
                            ),
                          ),
                          IconButton(
                            tooltip: _showSubtitles ? '隐藏字幕欣赏立绘' : '显示通话字幕',
                            onPressed: () =>
                                setState(() => _showSubtitles = !_showSubtitles),
                            icon: Icon(
                              _showSubtitles
                                  ? Icons.subtitles_rounded
                                  : Icons.subtitles_off_rounded,
                              color: Colors.white,
                            ),
                          ),
                        ],
                      ),
                    ),

                    // 中部呼吸声波脉冲徽章（给立绘留出大面积观赏视野）
                    const Spacer(),
                    AnimatedBuilder(
                      animation: _waveCtrl,
                      builder: (_, __) {
                        final v = _waveCtrl.value;
                        final ringScale = 1.0 + (_speaking ? 0.22 : 0.1) * v;
                        return Stack(
                          alignment: Alignment.center,
                          children: [
                            Transform.scale(
                              scale: ringScale,
                              child: Container(
                                width: 92,
                                height: 92,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: accent.withValues(
                                      alpha: _speaking ? 0.55 : 0.28,
                                    ),
                                    width: 2,
                                  ),
                                ),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.48),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: accent.withValues(alpha: 0.52),
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _speaking
                                        ? Icons.graphic_eq_rounded
                                        : Icons.phone_in_talk_rounded,
                                    size: 16,
                                    color: accent,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    _speaking
                                        ? '正在播报语音…'
                                        : _sending
                                            ? '轻声回应中…'
                                            : '深夜专线已接通',
                                    style: const TextStyle(
                                      fontSize: 12.2,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 14),

                    // 实时通话字幕卡
                    if (_showSubtitles)
                      Container(
                        constraints: const BoxConstraints(maxHeight: 196),
                        margin: const EdgeInsets.symmetric(horizontal: 14),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.54),
                          borderRadius: BorderRadius.circular(18),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.14),
                          ),
                        ),
                        child: ListView.separated(
                          controller: _transcriptScroll,
                          shrinkWrap: true,
                          itemCount: _lines.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (_, idx) {
                            final line = _lines[idx];
                            final isUser = line.role == 'user';
                            return Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  isUser ? '我：' : '$name：',
                                  style: TextStyle(
                                    fontSize: 12.6,
                                    fontWeight: FontWeight.w800,
                                    color: isUser
                                        ? const Color(0xFF7DD3FC)
                                        : accent,
                                  ),
                                ),
                                Expanded(
                                  child: Text(
                                    line.text,
                                    style: const TextStyle(
                                      fontSize: 13.2,
                                      height: 1.5,
                                      color: Colors.white,
                                    ),
                                  ),
                                ),
                                if (!isUser && line.audioUrl.isNotEmpty)
                                  IconButton(
                                    tooltip: '重播这句语音',
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    padding: EdgeInsets.zero,
                                    onPressed: () =>
                                        _playAudio(line.audioUrl, line.durationSec),
                                    icon: Icon(
                                      Icons.play_circle_outline_rounded,
                                      size: 18,
                                      color: accent,
                                    ),
                                  ),
                              ],
                            );
                          },
                        ),
                      ),
                    const SizedBox(height: 10),

                    // 快捷口语胶囊
                    SizedBox(
                      height: 34,
                      child: ListView.separated(
                        padding: const EdgeInsets.symmetric(horizontal: 14),
                        scrollDirection: Axis.horizontal,
                        itemCount: _quickPhrases.length,
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (_, idx) {
                          final phrase = _quickPhrases[idx];
                          return ActionChip(
                            label: Text(
                              phrase,
                              style: const TextStyle(
                                fontSize: 12,
                                color: Colors.white,
                              ),
                            ),
                            backgroundColor: Colors.white.withValues(alpha: 0.12),
                            side: BorderSide(
                              color: Colors.white.withValues(alpha: 0.2),
                            ),
                            onPressed: _sending ? null : () => _sendLine(phrase),
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 10),

                    // 底部输入与红色挂断键
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _inputCtrl,
                              style: const TextStyle(
                                fontSize: 14,
                                color: Colors.white,
                              ),
                              textInputAction: TextInputAction.send,
                              onSubmitted: (_) => _sendLine(),
                              decoration: InputDecoration(
                                hintText: '对着话筒说点什么（回车直说）…',
                                hintStyle: TextStyle(
                                  color: Colors.white.withValues(alpha: 0.55),
                                  fontSize: 13,
                                ),
                                filled: true,
                                fillColor: Colors.white.withValues(alpha: 0.12),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 12,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(999),
                                  borderSide: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.2),
                                  ),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(999),
                                  borderSide: BorderSide(
                                    color: Colors.white.withValues(alpha: 0.2),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filled(
                            tooltip: '发送语音台词',
                            onPressed: _sending ? null : () => _sendLine(),
                            style: IconButton.styleFrom(
                              backgroundColor: accent,
                              foregroundColor: Colors.white,
                              fixedSize: const Size(44, 44),
                            ),
                            icon: _sending
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: Colors.white,
                                    ),
                                  )
                                : const Icon(Icons.send_rounded, size: 19),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filled(
                            key: const Key('voice_call_hangup_button'),
                            tooltip: '挂断并记入私聊',
                            onPressed: _ending ? null : _hangUp,
                            style: IconButton.styleFrom(
                              backgroundColor: const Color(0xFFEF4444),
                              foregroundColor: Colors.white,
                              fixedSize: const Size(48, 48),
                            ),
                            icon: const Icon(Icons.call_end_rounded, size: 22),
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
