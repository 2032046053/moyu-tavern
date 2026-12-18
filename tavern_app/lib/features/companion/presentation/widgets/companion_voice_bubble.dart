import 'dart:async';
import 'package:flutter/material.dart';

import '../../../../core/audio/tts_audio_player.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';

String _resolveCompanionAudioUrl(String raw) {
  final clean = raw.trim();
  if (clean.startsWith('http://') || clean.startsWith('https://')) return clean;
  final base = TavernApiClient.instance.baseUrl.replaceAll(RegExp(r'/+$'), '');
  final path = clean.startsWith('/') ? clean : '/$clean';
  return '$base$path';
}

/// 微信风格伴侣语音消息气泡（支持跨平台播放、波形动画、未读红点与「转文字」展开/收起）。
class CompanionVoiceBubble extends StatefulWidget {
  const CompanionVoiceBubble({
    super.key,
    required this.messageId,
    required this.characterId,
    required this.audioUrl,
    required this.durationSec,
    required this.transcript,
    required this.accentColor,
    required this.textColor,
    this.voiceId = '',
    this.isUser = false,
  });

  final String messageId;
  final String characterId;
  final String audioUrl;
  final int durationSec;
  final String transcript;
  final Color accentColor;
  final Color textColor;
  final String voiceId;
  final bool isUser;

  static final ValueNotifier<String?> activeIdNotifier =
      ValueNotifier<String?>(null);

  @override
  State<CompanionVoiceBubble> createState() => _CompanionVoiceBubbleState();
}

class _CompanionVoiceBubbleState extends State<CompanionVoiceBubble> {
  bool _played = false;
  bool _loading = false;
  bool _showTranscript = false;
  String? _resolvedAudioUrl;
  int _waveFrame = 2;
  Timer? _waveTimer;

  bool get _isPlaying =>
      CompanionVoiceBubble.activeIdNotifier.value == widget.messageId;

  @override
  void initState() {
    super.initState();
    _resolvedAudioUrl =
        widget.audioUrl.trim().isNotEmpty ? widget.audioUrl.trim() : null;
    CompanionVoiceBubble.activeIdNotifier.addListener(_onActiveChanged);
  }

  @override
  void didUpdateWidget(covariant CompanionVoiceBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.messageId != widget.messageId) {
      _played = false;
      _loading = false;
      _showTranscript = false;
      _resolvedAudioUrl =
          widget.audioUrl.trim().isNotEmpty ? widget.audioUrl.trim() : null;
      _onActiveChanged();
    } else if (oldWidget.audioUrl != widget.audioUrl &&
        widget.audioUrl.trim().isNotEmpty) {
      _resolvedAudioUrl = widget.audioUrl.trim();
    }
  }

  @override
  void dispose() {
    _waveTimer?.cancel();
    CompanionVoiceBubble.activeIdNotifier.removeListener(_onActiveChanged);
    if (_isPlaying) {
      CompanionVoiceBubble.activeIdNotifier.value = null;
      unawaited(TtsAudioPlayer.instance.stop());
    }
    super.dispose();
  }

  void _onActiveChanged() {
    if (!mounted) return;
    if (_isPlaying) {
      _waveTimer ??= Timer.periodic(const Duration(milliseconds: 280), (_) {
        if (!mounted || !_isPlaying) return;
        setState(() => _waveFrame = (_waveFrame + 1) % 3);
      });
    } else {
      _waveTimer?.cancel();
      _waveTimer = null;
      _waveFrame = 2;
    }
    setState(() {});
  }

  Future<void> _togglePlay() async {
    if (_loading) return;
    if (_isPlaying) {
      CompanionVoiceBubble.activeIdNotifier.value = null;
      await TtsAudioPlayer.instance.stop();
      return;
    }

    setState(() {
      _played = true;
      _loading = true;
    });

    try {
      var relUrl = _resolvedAudioUrl ?? '';
      if (relUrl.isEmpty && widget.transcript.trim().isNotEmpty) {
        final res = await TavernApiClient.instance.postJson(
          '/api/companion/voice/synthesize',
          {
            'characterId': widget.characterId,
            'text': widget.transcript.trim(),
            if (widget.voiceId.isNotEmpty) 'voiceId': widget.voiceId,
          },
        );
        relUrl = (res['audioUrl'] ?? '').toString().trim();
        if (relUrl.isNotEmpty) _resolvedAudioUrl = relUrl;
      }

      if (relUrl.isEmpty) {
        if (mounted) {
          setState(() => _loading = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('暂无可播放的语音音频'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
        return;
      }

      final fullUrl = _resolveCompanionAudioUrl(relUrl);
      CompanionVoiceBubble.activeIdNotifier.value = widget.messageId;
      if (mounted) setState(() => _loading = false);

      await TtsAudioPlayer.instance.playUrl(
        url: fullUrl,
        speed: 1.0,
        fallbackDurationSec: widget.durationSec.clamp(2, 60),
        onCompleted: () {
          if (CompanionVoiceBubble.activeIdNotifier.value == widget.messageId) {
            CompanionVoiceBubble.activeIdNotifier.value = null;
          }
        },
        onError: (err) {
          if (CompanionVoiceBubble.activeIdNotifier.value == widget.messageId) {
            CompanionVoiceBubble.activeIdNotifier.value = null;
          }
          if (mounted && err.trim().isNotEmpty) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text('语音播放失败：$err'),
                behavior: SnackBarBehavior.floating,
              ),
            );
          }
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() => _loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e is ApiException ? e.message : '语音合成失败'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final dur = widget.durationSec.clamp(1, 60);
    final barWidth = (118.0 + dur * 7.5).clamp(124.0, 226.0);
    final hasTranscript = widget.transcript.trim().isNotEmpty;

    return LayoutBuilder(
      builder: (context, constraints) {
        final safeBarWidth = constraints.maxWidth.isFinite
            ? barWidth.clamp(112.0, constraints.maxWidth.clamp(112.0, 240.0))
            : barWidth;
        return Column(
          crossAxisAlignment:
              widget.isUser ? CrossAxisAlignment.end : CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Material(
              type: MaterialType.transparency,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: _togglePlay,
                child: SizedBox(
                  width: safeBarWidth,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_loading)
                          SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: widget.accentColor,
                            ),
                          )
                        else
                          _VoiceWaveGlyph(
                            activeFrame: _isPlaying ? _waveFrame : 2,
                            isPlaying: _isPlaying,
                            color: widget.textColor,
                          ),
                        const SizedBox(width: 8),
                        Text(
                          '$dur"',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: widget.textColor,
                          ),
                        ),
                        if (!_played && !widget.isUser) ...[
                          const SizedBox(width: 6),
                          Container(
                            width: 7,
                            height: 7,
                            decoration: const BoxDecoration(
                              color: Color(0xFFEF4444),
                              shape: BoxShape.circle,
                            ),
                          ),
                        ],
                        const Spacer(),
                        if (hasTranscript)
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onTap: () => setState(
                                () => _showTranscript = !_showTranscript,
                              ),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 7.5,
                                  vertical: 2.5,
                                ),
                                decoration: BoxDecoration(
                                  color:
                                      widget.accentColor.withOpacityCompat(0.14),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: widget.accentColor
                                        .withOpacityCompat(0.28),
                                    width: 0.7,
                                  ),
                                ),
                                child: Text(
                                  _showTranscript ? '收起' : '转文字',
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w700,
                                    color: widget.accentColor,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            ClipRect(
              child: AnimatedSize(
                duration: const Duration(milliseconds: 180),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topLeft,
                child: (_showTranscript && hasTranscript)
                    ? Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Container(
                          padding: const EdgeInsets.only(top: 6),
                          decoration: BoxDecoration(
                            border: Border(
                              top: BorderSide(
                                color:
                                    tokens.glassBorder.withOpacityCompat(0.55),
                              ),
                            ),
                          ),
                          child: Text(
                            widget.transcript,
                            style: TextStyle(
                              fontSize: 13.2,
                              height: 1.48,
                              color: widget.textColor.withOpacityCompat(0.92),
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _VoiceWaveGlyph extends StatelessWidget {
  const _VoiceWaveGlyph({
    required this.activeFrame,
    required this.isPlaying,
    required this.color,
  });

  final int activeFrame;
  final bool isPlaying;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final heights = isPlaying
        ? <double>[
            activeFrame == 0 ? 14 : 6,
            activeFrame == 1 ? 15 : 9,
            activeFrame == 2 ? 14 : 7,
          ]
        : const <double>[6, 11, 14];
    return SizedBox(
      width: 18,
      height: 16,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (final h in heights)
            AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              width: 3,
              height: h,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
        ],
      ),
    );
  }
}

/// 离开伴侣私聊/群聊页面时统一停止所有伴侣语音气泡与文本转语音播放。
void stopCompanionVoicePlayback() {
  CompanionVoiceBubble.activeIdNotifier.value = null;
  unawaited(TtsAudioPlayer.instance.stop());
}

/// 按需将任意角色文本气泡合成为语音并直接播放。
Future<void> playCompanionTextAsVoice(
  BuildContext context, {
  required String characterId,
  required String text,
  String voiceId = '',
}) async {
  final clean = text.trim();
  if (clean.isEmpty) return;
  CompanionVoiceBubble.activeIdNotifier.value = null;
  try {
    final res = await TavernApiClient.instance.postJson(
      '/api/companion/voice/synthesize',
      {
        'characterId': characterId,
        'text': clean,
        if (voiceId.isNotEmpty) 'voiceId': voiceId,
      },
    );
    final rawUrl = (res['audioUrl'] ?? '').toString().trim();
    if (rawUrl.isEmpty) return;
    final fullUrl = _resolveCompanionAudioUrl(rawUrl);
    final dur = (res['durationSec'] as num?)?.round() ?? 5;
    await TtsAudioPlayer.instance.playUrl(
      url: fullUrl,
      speed: 1.0,
      fallbackDurationSec: dur.clamp(2, 60),
      onCompleted: () {},
      onError: (err) {
        if (context.mounted && err.trim().isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('语音播放失败：$err'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      },
    );
  } catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e is ApiException ? e.message : '语音合成失败'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }
}
