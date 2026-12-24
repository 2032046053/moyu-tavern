import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/theme/tavern_theme.dart';
import '../../../../shared/widgets/tavern_portrait_image.dart';
import '../../../image_gen/domain/image_gen_models.dart';
import '../../../image_gen/presentation/image_gen_studio_widgets.dart';
import '../../domain/chat_message.dart';
import '../../domain/chat_novel_exporter.dart';
import 'stage_micro_fx.dart';

// ═══════════════════════════════════════════════════════════════════
// 1. 本场剧目场记本与好感曲线（Session Chronicle & Affinity Curve）
//    零 Token 纯本地即时分析：回合/字数/对话占比 + 好感曲线 + 场次跳转 + 本场 CG 画廊
// ═══════════════════════════════════════════════════════════════════

@immutable
class AffinityPoint {
  const AffinityPoint({
    required this.floor,
    required this.messageId,
    required this.affinity,
    required this.mood,
    required this.location,
    required this.timeText,
  });

  final int floor;
  final String messageId;
  final int affinity;
  final String mood;
  final String location;
  final String timeText;
}

@immutable
class ChronicleSceneNode {
  const ChronicleSceneNode({
    required this.floor,
    required this.messageId,
    required this.location,
    required this.timeText,
    required this.mood,
    required this.excerpt,
    this.affinity,
  });

  final int floor;
  final String messageId;
  final String location;
  final String timeText;
  final String mood;
  final String excerpt;
  final int? affinity;
}

@immutable
class ChronicleIllustrationEntry {
  const ChronicleIllustrationEntry({
    required this.floor,
    required this.messageId,
    required this.item,
  });

  final int floor;
  final String messageId;
  final MessageIllustrationItem item;
}

@immutable
class SessionChronicleSummary {
  const SessionChronicleSummary({
    required this.totalTurns,
    required this.assistantReplies,
    required this.totalChars,
    required this.dialogueRatio,
    required this.affinityPoints,
    required this.sceneTransitions,
    required this.illustrations,
  });

  final int totalTurns;
  final int assistantReplies;
  final int totalChars;
  final double dialogueRatio;
  final List<AffinityPoint> affinityPoints;
  final List<ChronicleSceneNode> sceneTransitions;
  final List<ChronicleIllustrationEntry> illustrations;

  int? get currentAffinity =>
      affinityPoints.isEmpty ? null : affinityPoints.last.affinity;

  int? get peakAffinity {
    if (affinityPoints.isEmpty) return null;
    var best = affinityPoints.first.affinity;
    for (final p in affinityPoints) {
      if (p.affinity > best) best = p.affinity;
    }
    return best;
  }

  int? get affinityDeltaFromStart {
    if (affinityPoints.length < 2) return null;
    return affinityPoints.last.affinity - affinityPoints.first.affinity;
  }

  BondMilestoneInfo? get nextMilestone {
    final cur = currentAffinity;
    if (cur == null) return null;
    for (final m in BondMilestoneInfo.all) {
      if (cur < m.threshold) return m;
    }
    return null;
  }
}

class SessionChronicleAnalyzer {
  static final RegExp _dialogueRe = RegExp(
    r'「[^」\n]+」|『[^』\n]+』|“[^”\n]+”|"[^"\n]+"',
  );

  static SessionChronicleSummary analyze(List<ChatMessage> messages) {
    var totalTurns = 0;
    var assistantReplies = 0;
    var totalChars = 0;
    var dialogueChars = 0;
    final affinityPoints = <AffinityPoint>[];
    final scenes = <ChronicleSceneNode>[];
    final illustrations = <ChronicleIllustrationEntry>[];

    String lastLoc = '';
    String lastTime = '';

    for (var i = 0; i < messages.length; i++) {
      final msg = messages[i];
      if (msg.isStreaming) continue;
      final floor = i + 1;
      totalTurns++;
      if (msg.role == MessageRole.assistant) {
        assistantReplies++;
      }

      final clean = ChatNovelExporter.cleanMessageText(
        msg.content,
        stripThoughts: true,
        stripStatusTags: true,
      ).trim();

      if (clean.isNotEmpty) {
        totalChars += clean.replaceAll(RegExp(r'\s+'), '').length;
        for (final match in _dialogueRe.allMatches(clean)) {
          dialogueChars +=
              match.group(0)!.replaceAll(RegExp(r'\s+'), '').length;
        }
      }

      final status = msg.statusData;
      if (status != null) {
        final loc = status.location.trim();
        final time = status.timeText.trim();
        final mood = status.mood.trim();
        affinityPoints.add(
          AffinityPoint(
            floor: floor,
            messageId: msg.id,
            affinity: status.affinity.clamp(0, 100),
            mood: mood,
            location: loc,
            timeText: time,
          ),
        );

        final locChanged = loc.isNotEmpty && loc != lastLoc;
        final timeChanged = time.isNotEmpty && time != lastTime;
        if (scenes.isEmpty || locChanged || timeChanged) {
          if (loc.isNotEmpty) lastLoc = loc;
          if (time.isNotEmpty) lastTime = time;
          scenes.add(
            ChronicleSceneNode(
              floor: floor,
              messageId: msg.id,
              location: loc.isNotEmpty ? loc : '故事舞台',
              timeText: time,
              mood: mood,
              excerpt: _excerptOf(clean),
              affinity: status.affinity.clamp(0, 100),
            ),
          );
        }
      } else if (msg.role == MessageRole.assistant &&
          clean.isNotEmpty &&
          (scenes.isEmpty || floor - scenes.last.floor >= 8)) {
        scenes.add(
          ChronicleSceneNode(
            floor: floor,
            messageId: msg.id,
            location: '第 ${scenes.length + 1} 幕剧情',
            timeText: '',
            mood: '',
            excerpt: _excerptOf(clean),
          ),
        );
      }

      if (msg.illustrations.isNotEmpty) {
        for (final ill in msg.illustrations) {
          illustrations.add(
            ChronicleIllustrationEntry(
              floor: floor,
              messageId: msg.id,
              item: ill,
            ),
          );
        }
      }
    }

    final ratio =
        totalChars <= 0 ? 0.0 : (dialogueChars / totalChars).clamp(0.0, 1.0);
    return SessionChronicleSummary(
      totalTurns: totalTurns,
      assistantReplies: assistantReplies,
      totalChars: totalChars,
      dialogueRatio: ratio,
      affinityPoints: affinityPoints,
      sceneTransitions: scenes,
      illustrations: illustrations,
    );
  }

  static String _excerptOf(String clean) {
    final compact = clean.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (compact.isEmpty) return '（开启新篇章）';
    if (compact.length <= 58) return compact;
    return '${compact.substring(0, 58)}…';
  }

  static String formatWordCount(int count) {
    if (count >= 10000) {
      return '${(count / 10000).toStringAsFixed(1)}万字';
    }
    return '$count字';
  }
}

/// 弹出「本场剧目场记本与好感曲线」模态面板
Future<void> showSessionChronicleSheet(
  BuildContext context, {
  required String characterName,
  required Color accentColor,
  required List<ChatMessage> messages,
  required ValueChanged<String> onJumpToMessage,
  ValueChanged<String>? onUseIllustrationAsBackground,
  VoidCallback? onGenerateLatestIllustration,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _SessionChronicleSheet(
      characterName: characterName,
      accentColor: accentColor,
      messages: messages,
      onJumpToMessage: onJumpToMessage,
      onUseIllustrationAsBackground: onUseIllustrationAsBackground,
      onGenerateLatestIllustration: onGenerateLatestIllustration,
    ),
  );
}

class _SessionChronicleSheet extends StatefulWidget {
  const _SessionChronicleSheet({
    required this.characterName,
    required this.accentColor,
    required this.messages,
    required this.onJumpToMessage,
    this.onUseIllustrationAsBackground,
    this.onGenerateLatestIllustration,
  });

  final String characterName;
  final Color accentColor;
  final List<ChatMessage> messages;
  final ValueChanged<String> onJumpToMessage;
  final ValueChanged<String>? onUseIllustrationAsBackground;
  final VoidCallback? onGenerateLatestIllustration;

  @override
  State<_SessionChronicleSheet> createState() => _SessionChronicleSheetState();
}

class _SessionChronicleSheetState extends State<_SessionChronicleSheet> {
  late final SessionChronicleSummary _summary;
  int _tabIndex = 0; // 0 = 场次时间线, 1 = 本场 CG 画廊

  @override
  void initState() {
    super.initState();
    _summary = SessionChronicleAnalyzer.analyze(widget.messages);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final screenH = MediaQuery.sizeOf(context).height;
    final accent = widget.accentColor;

    return SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 660,
            maxHeight: screenH * 0.88,
          ),
          child: Container(
            key: const Key('session_chronicle_sheet'),
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            decoration: BoxDecoration(
              color: tokens.surfaceElevated.withValues(alpha: 0.98),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: accent.withValues(alpha: 0.40),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.28),
                  blurRadius: 28,
                  offset: const Offset(0, 10),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 顶部标题栏
                  Padding(
                    padding: const EdgeInsets.fromLTRB(18, 14, 10, 10),
                    child: Row(
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: BoxDecoration(
                            color: accent.withValues(
                              alpha: tokens.isDark ? 0.20 : 0.13,
                            ),
                            borderRadius: BorderRadius.circular(11),
                          ),
                          alignment: Alignment.center,
                          child: Icon(
                            Icons.auto_stories_rounded,
                            size: 18,
                            color: accent,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                '本场剧目场记本',
                                style: TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                              Text(
                                '与 ${widget.characterName} 的故事脉络与羁绊轨迹',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 11.8,
                                  color: tokens.secondaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: '关闭',
                          onPressed: () => Navigator.of(context).pop(),
                          icon: Icon(
                            Icons.close_rounded,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: tokens.glassBorder),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // 剧目数据概览四格卡（纯本地零开销统计）
                          LayoutBuilder(
                            builder: (ctx, box) {
                              final tileW = (box.maxWidth - 24) / 4;
                              final twoCol = tileW < 92;
                              final effectiveW =
                                  twoCol ? (box.maxWidth - 8) / 2 : tileW;
                              return Wrap(
                                spacing: 8,
                                runSpacing: 8,
                                children: [
                                  _ChronicleStatTile(
                                    width: effectiveW,
                                    label: '剧情回合',
                                    value: '${_summary.totalTurns} 幕',
                                    accent: accent,
                                  ),
                                  _ChronicleStatTile(
                                    width: effectiveW,
                                    label: '剧文字数',
                                    value: SessionChronicleAnalyzer
                                        .formatWordCount(_summary.totalChars),
                                    accent: accent,
                                  ),
                                  _ChronicleStatTile(
                                    width: effectiveW,
                                    label: '台词占比',
                                    value:
                                        '${(_summary.dialogueRatio * 100).round()}%',
                                    accent: accent,
                                  ),
                                  _ChronicleStatTile(
                                    width: effectiveW,
                                    label: '本场 CG',
                                    value: '${_summary.illustrations.length} 张',
                                    accent: accent,
                                  ),
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 14),

                          // 羁绊好感度曲线卡片
                          _AffinityCurveCard(
                            summary: _summary,
                            accentColor: accent,
                          ),
                          const SizedBox(height: 14),

                          // 场次时间线 / 本场 CG 画廊 切换胶囊（Wrap 自适应 360px 窄屏零溢出）
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              _ChronicleTabPill(
                                key: const Key('chronicle_tab_scenes'),
                                label:
                                    '🗺️ 场次时间线 (${_summary.sceneTransitions.length})',
                                selected: _tabIndex == 0,
                                accent: accent,
                                onTap: () => setState(() => _tabIndex = 0),
                              ),
                              _ChronicleTabPill(
                                key: const Key('chronicle_tab_cg'),
                                label:
                                    '🎨 本场 CG (${_summary.illustrations.length})',
                                selected: _tabIndex == 1,
                                accent: accent,
                                onTap: () => setState(() => _tabIndex = 1),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),

                          if (_tabIndex == 0)
                            _buildScenesList(context, tokens, accent)
                          else
                            _buildCgGallery(context, tokens, accent),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildScenesList(
    BuildContext context,
    TavernThemeTokens tokens,
    Color accent,
  ) {
    if (_summary.sceneTransitions.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: tokens.primaryText.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(16),
        ),
        child: Text(
          '故事才刚刚拉开帷幕，多聊几轮后这里会自动记录每一处场景转场，支持一键回跳。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 12.6, color: tokens.secondaryText),
        ),
      );
    }

    return Column(
      children: [
        for (var i = 0; i < _summary.sceneTransitions.length; i++) ...[
          _SceneTimelineTile(
            node: _summary.sceneTransitions[i],
            accent: accent,
            isLast: i == _summary.sceneTransitions.length - 1,
            onJump: () {
              final targetId = _summary.sceneTransitions[i].messageId;
              Navigator.of(context).pop();
              widget.onJumpToMessage(targetId);
            },
          ),
          if (i != _summary.sceneTransitions.length - 1)
            const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _buildCgGallery(
    BuildContext context,
    TavernThemeTokens tokens,
    Color accent,
  ) {
    if (_summary.illustrations.isEmpty) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 22),
        decoration: BoxDecoration(
          color: tokens.primaryText.withValues(alpha: 0.04),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: tokens.glassBorder),
        ),
        child: Column(
          children: [
            Icon(
              Icons.photo_library_outlined,
              size: 32,
              color: accent.withValues(alpha: 0.72),
            ),
            const SizedBox(height: 8),
            Text(
              '本场剧目尚未绘制剧情插画 CG',
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: tokens.primaryText,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '长按任意角色气泡或在输入框输入 /cg，即可让 AI 写词并绘制专属剧情插画',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
            if (widget.onGenerateLatestIllustration != null) ...[
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                key: const Key('chronicle_generate_cg_btn'),
                onPressed: () {
                  Navigator.of(context).pop();
                  widget.onGenerateLatestIllustration!();
                },
                icon: const Icon(Icons.brush_rounded, size: 16),
                label: const Text('为最新剧情画一张 CG'),
              ),
            ],
          ],
        ),
      );
    }

    return LayoutBuilder(
      builder: (ctx, box) {
        final cols = box.maxWidth >= 480 ? 3 : 2;
        final itemW = (box.maxWidth - (cols - 1) * 10) / cols;
        return Wrap(
          spacing: 10,
          runSpacing: 10,
          children: _summary.illustrations.map((entry) {
            final fullUrl = resolveIllustrationUrl(entry.item.url);
            return GestureDetector(
              key: Key('chronicle_cg_${entry.item.id}'),
              onTap: () => showIllustrationLightbox(
                context,
                item: entry.item,
                accentColor: accent,
                onUseAsBackground: widget.onUseIllustrationAsBackground,
              ),
              child: Container(
                width: itemW,
                height: itemW * 1.16,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: accent.withValues(alpha: 0.36),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    TavernPortraitImage(
                      source: fullUrl,
                      fit: BoxFit.cover,
                      enableVideo: false,
                      enableAnimation: false,
                    ),
                    Positioned(
                      left: 6,
                      bottom: 6,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2.5,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          '第 ${entry.floor} 幕',
                          style: const TextStyle(
                            fontSize: 10.6,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          }).toList(),
        );
      },
    );
  }
}

class _ChronicleStatTile extends StatelessWidget {
  const _ChronicleStatTile({
    required this.width,
    required this.label,
    required this.value,
    required this.accent,
  });

  final double width;
  final String label;
  final String value;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Container(
      width: width,
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: tokens.isDark ? 0.12 : 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: accent.withValues(alpha: 0.24),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11.2,
              color: tokens.secondaryText,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            value,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w900,
              color: tokens.primaryText,
            ),
          ),
        ],
      ),
    );
  }
}

class _AffinityCurveCard extends StatelessWidget {
  const _AffinityCurveCard({
    required this.summary,
    required this.accentColor,
  });

  final SessionChronicleSummary summary;
  final Color accentColor;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final pts = summary.affinityPoints;
    final cur = summary.currentAffinity;
    final peak = summary.peakAffinity;
    final delta = summary.affinityDeltaFromStart;
    final nextM = summary.nextMilestone;

    return Container(
      key: const Key('chronicle_affinity_curve_card'),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: tokens.primaryText.withValues(alpha: tokens.isDark ? 0.05 : 0.03),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.favorite_rounded, size: 16, color: accentColor),
                  const SizedBox(width: 6),
                  Text(
                    '羁绊好感度曲线',
                    style: TextStyle(
                      fontSize: 13.4,
                      fontWeight: FontWeight.w800,
                      color: tokens.primaryText,
                    ),
                  ),
                ],
              ),
              if (cur != null)
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 2.5,
                  ),
                  decoration: BoxDecoration(
                    color: accentColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    delta != null
                        ? '当前 $cur  峰值 $peak  (${delta >= 0 ? '+$delta' : '$delta'})'
                        : '当前 $cur / 100',
                    style: TextStyle(
                      fontSize: 11.2,
                      fontWeight: FontWeight.w700,
                      color: accentColor,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          if (pts.length >= 2)
            SizedBox(
              key: const Key('chronicle_affinity_chart'),
              height: 104,
              width: double.infinity,
              child: CustomPaint(
                painter: _AffinityCurvePainter(
                  points: pts,
                  accentColor: accentColor,
                  gridColor: tokens.glassBorder,
                  labelColor: tokens.secondaryText,
                ),
              ),
            )
          else if (cur != null) ...[
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: LinearProgressIndicator(
                value: (cur / 100).clamp(0.0, 1.0),
                minHeight: 8,
                backgroundColor: tokens.glassBorder,
                valueColor: AlwaysStoppedAnimation<Color>(accentColor),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              nextM != null
                  ? '再聊几轮即可绘出折线轨迹，距离下一羁绊「${nextM.title}」还差 ${nextM.threshold - cur} 点'
                  : '已达成最高羁绊境界，继续谱写你们的专属回忆吧 ✨',
              style: TextStyle(fontSize: 11.8, color: tokens.secondaryText),
            ),
          ] else
            Text(
              '继续互动触发角色状态栏后，这里会自动绘出专属好感度走势曲线 ✨',
              style: TextStyle(fontSize: 12, color: tokens.secondaryText),
            ),
        ],
      ),
    );
  }
}

class _AffinityCurvePainter extends CustomPainter {
  const _AffinityCurvePainter({
    required this.points,
    required this.accentColor,
    required this.gridColor,
    required this.labelColor,
  });

  final List<AffinityPoint> points;
  final Color accentColor;
  final Color gridColor;
  final Color labelColor;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2 || size.width <= 20 || size.height <= 20) return;

    const padL = 28.0;
    const padR = 10.0;
    const padT = 10.0;
    const padB = 18.0;
    final chartW = size.width - padL - padR;
    final chartH = size.height - padT - padB;
    if (chartW <= 0 || chartH <= 0) return;

    var minVal = points.first.affinity;
    var maxVal = points.first.affinity;
    for (final p in points) {
      if (p.affinity < minVal) minVal = p.affinity;
      if (p.affinity > maxVal) maxVal = p.affinity;
    }
    final domainMin = math.max(0, ((minVal - 8) ~/ 5) * 5);
    final domainMax = math.min(100, math.max(domainMin + 15, ((maxVal + 8) ~/ 5) * 5));
    final span = math.max(1, domainMax - domainMin);

    double yFor(int v) {
      final norm = ((v - domainMin) / span).clamp(0.0, 1.0);
      return padT + chartH * (1.0 - norm);
    }

    // 水平网格与刻度文字
    final gridPaint = Paint()
      ..color = gridColor.withValues(alpha: 0.45)
      ..strokeWidth = 0.8;
    for (final tick in <int>[domainMin, (domainMin + domainMax) ~/ 2, domainMax]) {
      final y = yFor(tick);
      canvas.drawLine(Offset(padL, y), Offset(size.width - padR, y), gridPaint);
      final tp = TextPainter(
        text: TextSpan(
          text: '$tick',
          style: TextStyle(fontSize: 9.5, color: labelColor),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(padL - tp.width - 5, y - tp.height / 2));
    }

    // 计算坐标点
    final coords = <Offset>[];
    for (var i = 0; i < points.length; i++) {
      final t = i / (points.length - 1);
      coords.add(Offset(padL + chartW * t, yFor(points[i].affinity)));
    }

    // 平滑曲线路径
    final linePath = Path()..moveTo(coords.first.dx, coords.first.dy);
    for (var i = 0; i < coords.length - 1; i++) {
      final p0 = coords[i];
      final p1 = coords[i + 1];
      final midX = (p0.dx + p1.dx) / 2;
      linePath.cubicTo(midX, p0.dy, midX, p1.dy, p1.dx, p1.dy);
    }

    // 曲线下方柔和渐变填充
    final fillPath = Path.from(linePath)
      ..lineTo(coords.last.dx, padT + chartH)
      ..lineTo(coords.first.dx, padT + chartH)
      ..close();
    final fillPaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [
          accentColor.withValues(alpha: 0.30),
          accentColor.withValues(alpha: 0.02),
        ],
      ).createShader(Rect.fromLTWH(padL, padT, chartW, chartH));
    canvas.drawPath(fillPath, fillPaint);

    // 描边
    final linePaint = Paint()
      ..color = accentColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    canvas.drawPath(linePath, linePaint);

    // 节点圆点
    final dotFill = Paint()..color = accentColor;
    final dotHalo = Paint()..color = Colors.white;
    for (var i = 0; i < coords.length; i++) {
      final isEdge = i == 0 || i == coords.length - 1;
      if (coords.length <= 16 || isEdge) {
        canvas.drawCircle(coords[i], isEdge ? 4.2 : 3.0, dotHalo);
        canvas.drawCircle(coords[i], isEdge ? 2.8 : 2.0, dotFill);
      }
    }

    // 首尾幕数标注
    final firstLabel = TextPainter(
      text: TextSpan(
        text: '第${points.first.floor}幕',
        style: TextStyle(fontSize: 9.5, color: labelColor),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    firstLabel.paint(canvas, Offset(padL, padT + chartH + 4));

    final lastLabel = TextPainter(
      text: TextSpan(
        text: '第${points.last.floor}幕',
        style: TextStyle(fontSize: 9.5, color: labelColor),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    lastLabel.paint(
      canvas,
      Offset(size.width - padR - lastLabel.width, padT + chartH + 4),
    );
  }

  @override
  bool shouldRepaint(covariant _AffinityCurvePainter oldDelegate) {
    return oldDelegate.points != points ||
        oldDelegate.accentColor != accentColor;
  }
}

class _ChronicleTabPill extends StatelessWidget {
  const _ChronicleTabPill({
    super.key,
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
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(999),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6.5),
          decoration: BoxDecoration(
            color: selected
                ? accent.withValues(alpha: tokens.isDark ? 0.24 : 0.16)
                : tokens.primaryText.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: selected
                  ? accent.withValues(alpha: 0.65)
                  : tokens.glassBorder,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.2,
              fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
              color: selected ? accent : tokens.secondaryText,
            ),
          ),
        ),
      ),
    );
  }
}

class _SceneTimelineTile extends StatelessWidget {
  const _SceneTimelineTile({
    required this.node,
    required this.accent,
    required this.isLast,
    required this.onJump,
  });

  final ChronicleSceneNode node;
  final Color accent;
  final bool isLast;
  final VoidCallback onJump;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        key: Key('chronicle_scene_floor_${node.floor}'),
        borderRadius: BorderRadius.circular(14),
        onTap: onJump,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: BoxDecoration(
            color: tokens.primaryText.withValues(alpha: 0.04),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: tokens.glassBorder),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                margin: const EdgeInsets.only(top: 2),
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '#${node.floor}',
                  style: TextStyle(
                    fontSize: 11.2,
                    fontWeight: FontWeight.w800,
                    color: accent,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text(
                          node.location,
                          style: TextStyle(
                            fontSize: 13.0,
                            fontWeight: FontWeight.w800,
                            color: tokens.primaryText,
                          ),
                        ),
                        if (node.timeText.isNotEmpty)
                          Text(
                            node.timeText,
                            style: TextStyle(
                              fontSize: 11.2,
                              color: tokens.secondaryText,
                            ),
                          ),
                        if (node.affinity != null)
                          Text(
                            '♥ ${node.affinity}',
                            style: TextStyle(
                              fontSize: 11.2,
                              fontWeight: FontWeight.w700,
                              color: accent,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      node.excerpt,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.0,
                        height: 1.45,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.north_east_rounded,
                size: 16,
                color: tokens.secondaryText,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 2. 随身行囊 · 角色赠礼互动（Tavern Gift & Prop Drawer）
//    零遮挡按需弹起：12 款氛围礼物 + 自定义礼物，支持「填入微调」或「直接递给 TA」
// ═══════════════════════════════════════════════════════════════════

@immutable
class TavernGiftItem {
  const TavernGiftItem({
    required this.id,
    required this.emoji,
    required this.name,
    required this.category,
    required this.tagline,
    required this.buildPrompt,
  });

  final String id;
  final String emoji;
  final String name;
  final String category; // 'drink' | 'keepsake' | 'mood'
  final String tagline;
  final String Function(String charName) buildPrompt;

  static final List<TavernGiftItem> presets = <TavernGiftItem>[
    TavernGiftItem(
      id: 'matcha_latte',
      emoji: '🍵',
      name: '温热抹茶拿铁',
      category: 'drink',
      tagline: '微糖奶泡，舒缓疲惫',
      buildPrompt: (n) =>
          '*从牛皮纸袋里取出还冒着细密热气的抹茶拿铁，轻轻推到$n手边* 「路过转角那家小店顺手买的，微糖少冰，趁热喝一口吧。」',
    ),
    TavernGiftItem(
      id: 'fried_tofu',
      emoji: '🦊',
      name: '焦香炸油豆腐',
      category: 'drink',
      tagline: '外酥里嫩，刷满甜酱油',
      buildPrompt: (n) =>
          '*拆开还透着油纸香气的温热食盒，夹起一块外酥里嫩的炸油豆腐递过去* 「刚出锅还烫手呢，配着今晚的风吃刚好，尝尝看？」',
    ),
    TavernGiftItem(
      id: 'mulled_wine',
      emoji: '🍷',
      name: '桂花热红酒',
      category: 'drink',
      tagline: '橙片桂花，深夜微醺',
      buildPrompt: (n) =>
          '*把两只温热的玻璃杯放到桌沿，杯口浮着橙片与细碎桂花* 「今晚气温有点凉，我慢煮了点桂花热红酒，先捧着暖暖手吧。」',
    ),
    TavernGiftItem(
      id: 'strawberry_soda',
      emoji: '🍓',
      name: '冰镇草莓汽水',
      category: 'drink',
      tagline: '粉红气泡，清甜提神',
      buildPrompt: (n) =>
          '*拧开冒着细密气泡的粉红玻璃瓶，顺手擦掉瓶壁的水珠递给$n* 「冰得刚刚好，第一口留给你。」',
    ),
    TavernGiftItem(
      id: 'postcard',
      emoji: '💌',
      name: '手写明信片',
      category: 'keepsake',
      tagline: '几行认真写就的小字',
      buildPrompt: (n) =>
          '*从外套内袋里摸出一张边角微卷的风景明信片，背面写着几行认真的字，悄悄塞进$n掌心* 「刚才路过邮局突然想起你，就顺手写了张卡片给你。」',
    ),
    TavernGiftItem(
      id: 'pocket_watch',
      emoji: '🕰️',
      name: '星纹银怀表',
      category: 'keepsake',
      tagline: '旧货摊淘来的精致小物',
      buildPrompt: (n) =>
          '*摊开掌心，一枚刻着细密星纹的银色旧怀表在灯光下泛着柔和光泽，轻轻放到$n面前* 「在旧货摊一眼就看中了，觉得特别衬你。」',
    ),
    TavernGiftItem(
      id: 'wind_chime',
      emoji: '🎐',
      name: '手作玻璃风铃',
      category: 'keepsake',
      tagline: '微风拂过，清脆叮当',
      buildPrompt: (n) =>
          '*举起一只彩绘玻璃风铃，轻轻一晃便传出清脆的叮当声，笑着递给$n* 「挂在窗边的话，每次起风大概都会想起今天吧。」',
    ),
    TavernGiftItem(
      id: 'star_jar',
      emoji: '🌌',
      name: '星空许愿瓶',
      category: 'keepsake',
      tagline: '摇晃时泛出柔和微光',
      buildPrompt: (n) =>
          '*递过一只装着荧光星砂与折纸小星的微型玻璃瓶，轻轻一晃便亮起柔和碎光* 「听说对着它许愿很灵，送你留作今晚的纪念。」',
    ),
    TavernGiftItem(
      id: 'cashmere_shawl',
      emoji: '🧣',
      name: '柔软羊绒披肩',
      category: 'mood',
      tagline: '轻轻披在肩头挡风',
      buildPrompt: (n) =>
          '*展开叠得整整齐齐的浅色羊绒披肩，轻轻替$n披在肩头，顺手理平领口* 「夜里风起得快，披着点别着凉了。」',
    ),
    TavernGiftItem(
      id: 'clear_umbrella',
      emoji: '🌂',
      name: '透明长柄晴雨伞',
      category: 'mood',
      tagline: '雨夜共撑的浪漫引子',
      buildPrompt: (n) =>
          '*把一把轻巧的透明长柄伞靠在$n手边，抬头望了眼窗外* 「看天色待会儿说不定会落雨，这把伞先放你这里，或者等下一起走？」',
    ),
    TavernGiftItem(
      id: 'vinyl_record',
      emoji: '💿',
      name: '复古黑胶唱片',
      category: 'mood',
      tagline: '慵懒爵士，烘托气氛',
      buildPrompt: (n) =>
          '*小心托着一张老唱片封面递到$n眼前* 「淘到一张特别适合这种时候听的爵士黑胶，要不要现在放来当我们的背景乐？」',
    ),
    TavernGiftItem(
      id: 'polaroid_cam',
      emoji: '📷',
      name: '复古拍立得',
      category: 'mood',
      tagline: '定格此刻瞬间',
      buildPrompt: (n) =>
          '*举起挂在腕间的复古拍立得，冲$n笑得眉眼弯弯* 「现在的光线刚刚好，要不要一起拍一张只属于今晚的纪念照？」',
    ),
  ];

  static String buildCustomGiftPrompt(String charName, String giftName) {
    final clean = giftName.trim();
    return '*笑着拿出一份精心准备好的「$clean」，轻轻递到$charName面前* 「刚好想到你可能会喜欢，收下这份小礼物吧。」';
  }
}

/// 弹出「随身行囊 · 角色赠礼互动」抽屉
Future<void> showTavernGiftSheet(
  BuildContext context, {
  required String characterName,
  required Color accentColor,
  required ValueChanged<String> onFillInput,
  required ValueChanged<String> onSendDirectly,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _TavernGiftSheet(
      characterName: characterName,
      accentColor: accentColor,
      onFillInput: onFillInput,
      onSendDirectly: onSendDirectly,
    ),
  );
}

class _TavernGiftSheet extends StatefulWidget {
  const _TavernGiftSheet({
    required this.characterName,
    required this.accentColor,
    required this.onFillInput,
    required this.onSendDirectly,
  });

  final String characterName;
  final Color accentColor;
  final ValueChanged<String> onFillInput;
  final ValueChanged<String> onSendDirectly;

  @override
  State<_TavernGiftSheet> createState() => _TavernGiftSheetState();
}

class _TavernGiftSheetState extends State<_TavernGiftSheet> {
  String _category = 'all';
  TavernGiftItem? _selected;
  final TextEditingController _customCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _selected = TavernGiftItem.presets.first;
  }

  @override
  void dispose() {
    _customCtrl.dispose();
    super.dispose();
  }

  String get _activePreviewText {
    final custom = _customCtrl.text.trim();
    if (custom.isNotEmpty) {
      return TavernGiftItem.buildCustomGiftPrompt(widget.characterName, custom);
    }
    return (_selected ?? TavernGiftItem.presets.first)
        .buildPrompt(widget.characterName);
  }

  List<TavernGiftItem> get _filteredGifts {
    if (_category == 'all') return TavernGiftItem.presets;
    return TavernGiftItem.presets
        .where((g) => g.category == _category)
        .toList();
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final accent = widget.accentColor;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final screenH = MediaQuery.sizeOf(context).height;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 620,
              maxHeight: screenH * 0.86,
            ),
            child: Container(
              key: const Key('tavern_gift_sheet'),
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withValues(alpha: 0.98),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: accent.withValues(alpha: 0.42),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.28),
                    blurRadius: 26,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              clipBehavior: Clip.antiAlias,
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 13, 10, 9),
                      child: Row(
                        children: [
                          const Text('🎁', style: TextStyle(fontSize: 20)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  '随身行囊 · 送给 ${widget.characterName}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                Text(
                                  '挑一件氛围小物打破冷场，生成细腻动作与对话',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.6,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(context).pop(),
                            icon: Icon(
                              Icons.close_rounded,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: tokens.glassBorder),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            // 分类筛选条
                            SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(
                                children: [
                                  for (final item in const [
                                    ('all', '全部行囊'),
                                    ('drink', '☕ 饮品甜点'),
                                    ('keepsake', '🎀 心意小物'),
                                    ('mood', '🌙 氛围道具'),
                                  ]) ...[
                                    ChoiceChip(
                                      selected: _category == item.$1,
                                      selectedColor:
                                          accent.withValues(alpha: 0.22),
                                      label: Text(
                                        item.$2,
                                        style: const TextStyle(fontSize: 12),
                                      ),
                                      visualDensity: VisualDensity.compact,
                                      onSelected: (_) => setState(
                                        () => _category = item.$1,
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(height: 10),

                            // 礼物网格（自适应 2~3 列，360px 零溢出）
                            LayoutBuilder(
                              builder: (ctx, box) {
                                final cols = box.maxWidth >= 460 ? 3 : 2;
                                final cardW =
                                    (box.maxWidth - (cols - 1) * 8) / cols;
                                return Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: _filteredGifts.map((gift) {
                                    final active =
                                        _customCtrl.text.trim().isEmpty &&
                                            _selected?.id == gift.id;
                                    return InkWell(
                                      key: Key('gift_card_${gift.id}'),
                                      borderRadius: BorderRadius.circular(14),
                                      onTap: () {
                                        HapticFeedback.selectionClick();
                                        setState(() {
                                          _customCtrl.clear();
                                          _selected = gift;
                                        });
                                      },
                                      child: AnimatedContainer(
                                        duration:
                                            const Duration(milliseconds: 150),
                                        width: cardW,
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 9,
                                        ),
                                        decoration: BoxDecoration(
                                          color: active
                                              ? accent.withValues(
                                                  alpha: tokens.isDark
                                                      ? 0.22
                                                      : 0.14,
                                                )
                                              : tokens.primaryText
                                                  .withValues(alpha: 0.04),
                                          borderRadius:
                                              BorderRadius.circular(14),
                                          border: Border.all(
                                            color: active
                                                ? accent.withValues(alpha: 0.72)
                                                : tokens.glassBorder,
                                            width: active ? 1.3 : 0.9,
                                          ),
                                        ),
                                        child: Row(
                                          children: [
                                            Text(
                                              gift.emoji,
                                              style:
                                                  const TextStyle(fontSize: 22),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Text(
                                                    gift.name,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 12.4,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      color: tokens.primaryText,
                                                    ),
                                                  ),
                                                  Text(
                                                    gift.tagline,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 10.6,
                                                      color:
                                                          tokens.secondaryText,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                  }).toList(),
                                );
                              },
                            ),
                            const SizedBox(height: 12),

                            // 自定义礼物输入框
                            TextField(
                              key: const Key('gift_custom_input'),
                              controller: _customCtrl,
                              onChanged: (_) => setState(() {}),
                              style: TextStyle(
                                fontSize: 13,
                                color: tokens.primaryText,
                              ),
                              decoration: InputDecoration(
                                isDense: true,
                                prefixIcon: const Icon(
                                  Icons.card_giftcard_rounded,
                                  size: 18,
                                ),
                                hintText: '或输入你想送的自定义礼物（如：一束蓝风铃、刚烤好的可颂）…',
                                hintStyle: TextStyle(
                                  fontSize: 12.2,
                                  color: tokens.secondaryText,
                                ),
                                filled: true,
                                fillColor:
                                    tokens.primaryText.withValues(alpha: 0.05),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide(
                                    color: tokens.glassBorder,
                                  ),
                                ),
                                enabledBorder: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(14),
                                  borderSide: BorderSide(
                                    color: tokens.glassBorder,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Divider(height: 1, color: tokens.glassBorder),
                    // 底部常驻预览与双按钮操作区（小屏单手无需滑到底即可一键赠礼）
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 8,
                            ),
                            decoration: BoxDecoration(
                              color: accent.withValues(
                                alpha: tokens.isDark ? 0.12 : 0.07,
                              ),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: accent.withValues(alpha: 0.30),
                              ),
                            ),
                            child: Text(
                              _activePreviewText,
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.0,
                                height: 1.45,
                                color: tokens.primaryText,
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  key: const Key('gift_fill_input_btn'),
                                  onPressed: () {
                                    final text = _activePreviewText;
                                    Navigator.of(context).pop();
                                    widget.onFillInput(text);
                                  },
                                  icon: const Icon(
                                    Icons.edit_note_rounded,
                                    size: 17,
                                  ),
                                  label: const Text('填入微调'),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: FilledButton.icon(
                                  key: const Key('gift_send_direct_btn'),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: accent,
                                    foregroundColor: Colors.white,
                                  ),
                                  onPressed: () {
                                    final text = _activePreviewText;
                                    Navigator.of(context).pop();
                                    widget.onSendDirectly(text);
                                  },
                                  icon: const Icon(
                                    Icons.volunteer_activism_rounded,
                                    size: 17,
                                  ),
                                  label: const Text('直接递给 TA'),
                                ),
                              ),
                            ],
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
      ),
    );
  }
}
