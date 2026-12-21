import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../domain/play_mode_models.dart';

/// 单人 AI 剧本杀 / 密室推理剧场（路由 `/mystery`）
/// 支持：3 套官方精品剧本 + 玩家自选 2~4 张角色卡组局 + 大厅公聊对质 + 小黑屋 1v1 私聊套话 + 场景搜证线索板 + 指认凶手结案评级
class MysteryTheaterScreen extends ConsumerStatefulWidget {
  const MysteryTheaterScreen({
    super.key,
    this.initialSession,
  });

  /// 便于单元测试直接进入推理主舞台
  final MysterySessionModel? initialSession;

  @override
  ConsumerState<MysteryTheaterScreen> createState() =>
      _MysteryTheaterScreenState();
}

class _MysteryTheaterScreenState extends ConsumerState<MysteryTheaterScreen> {
  List<MysteryScenarioSummary> _scenarios = PlayModesApiService.fallbackScenarios;
  List<MysterySessionModel> _sessions = const <MysterySessionModel>[];
  MysterySessionModel? _activeSession;

  bool _loadingLobby = true;
  bool _creating = false;
  bool _sendingPublic = false;
  bool _investigating = false;
  String? _targetSuspectId;
  int _mobileTab = 0; // 0: 大厅对质, 1: 搜证档案

  final TextEditingController _publicInputCtrl = TextEditingController();
  final ScrollController _publicScrollCtrl = ScrollController();

  @override
  void initState() {
    super.initState();
    if (widget.initialSession != null) {
      _activeSession = widget.initialSession;
      _loadingLobby = false;
    } else {
      _loadLobby();
    }
  }

  @override
  void dispose() {
    _publicInputCtrl.dispose();
    _publicScrollCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadLobby() async {
    setState(() => _loadingLobby = true);
    final results = await Future.wait([
      PlayModesApiService.instance.fetchMysteryScenarios(),
      PlayModesApiService.instance.fetchMysterySessions(),
    ]);
    if (!mounted) return;
    setState(() {
      _scenarios = results[0] as List<MysteryScenarioSummary>;
      _sessions = results[1] as List<MysterySessionModel>;
      _loadingLobby = false;
    });
  }

  /// 离线/游客模式本地体验剧本构造器
  MysterySessionModel _buildLocalDemoSession(String scenarioId) {
    final sc = _scenarios.firstWhere(
      (s) => s.id == scenarioId,
      orElse: () => _scenarios.first,
    );
    return MysterySessionModel(
      id: 'local_mys_${DateTime.now().millisecondsSinceEpoch}',
      scenarioId: sc.id,
      title: sc.title,
      synopsis: sc.synopsis,
      status: 'active',
      suspects: [
        for (var i = 0; i < sc.suspectNames.length; i++)
          MysterySuspectModel(
            id: 'local_sus_$i',
            name: sc.suspectNames[i],
            roleTitle: i == 0 ? '在场嘉宾 A' : (i == 1 ? '在场嘉宾 B' : '在场嘉宾 C'),
            accentColor: i == 0
                ? const Color(0xFFD4AF37)
                : (i == 1 ? const Color(0xFFA855F7) : const Color(0xFF38BDF8)),
            portraitUrl: '',
            publicAlibi: '案发时我一直在原位没有靠近过事发点，大家可以互相作证。',
          ),
      ],
      clues: const [
        MysteryClueModel(
          id: 'local_c1',
          spot: '走廊配电箱',
          title: '未搜查区域',
          detail: '点击「搜证」探索此处线索',
          discovered: false,
        ),
        MysteryClueModel(
          id: 'local_c2',
          spot: '事发现场桌面',
          title: '未搜查区域',
          detail: '点击「搜证」探索此处线索',
          discovered: false,
        ),
      ],
      discoveredClueCount: 0,
      totalClueCount: 2,
      publicMessages: [
        MysteryMessageModel(
          id: 'local_dm_0',
          role: 'system',
          speakerId: 'dm',
          speakerName: '剧场主持人 DM',
          accentColor: const Color(0xFFF59E0B),
          content:
              '【案件开启】${sc.synopsis}\n你可以直接在下方大厅公聊盘问，也可以点击嫌疑人头像拉进「小黑屋私聊」，别忘了搜证解锁物证！',
        ),
      ],
      privateChats: const {},
    );
  }

  Future<void> _startScenario(
    String scenarioId, {
    List<String> customCharacterIds = const <String>[],
    String customTheme = '',
  }) async {
    if (_creating) return;
    setState(() => _creating = true);
    try {
      MysterySessionModel session;
      if (!TavernApiClient.instance.hasToken) {
        session = _buildLocalDemoSession(scenarioId);
      } else {
        session = await PlayModesApiService.instance.createMysterySession(
          scenarioId: scenarioId,
          customCharacterIds: customCharacterIds,
          customTheme: customTheme,
        );
      }
      if (!mounted) return;
      setState(() {
        _activeSession = session;
        _sessions = [
          session,
          ..._sessions.where((s) => s.id != session.id),
        ];
        _targetSuspectId = null;
        _mobileTab = 0;
        _creating = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _creating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('开局失败：$e')),
      );
    }
  }

  void _openCustomCastDialog(List<CharacterCardModel> characters) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final selected = <String>{
      for (final c in characters.take(3)) c.id,
    };
    final themeCtrl = TextEditingController(text: '墨屿酒馆深夜秘宝失窃案');

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _DisposableModalScope(
        onDispose: themeCtrl.dispose,
        child: StatefulBuilder(
          builder: (ctx, setSheetState) {
            final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
            return SafeArea(
              top: false,
              child: Padding(
                padding: EdgeInsets.only(bottom: bottomInset),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 20),
                    decoration: BoxDecoration(
                      color: tokens.surfaceElevated.withValues(alpha: 0.97),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: tokens.accent.withValues(alpha: 0.4),
                      ),
                    ),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '🎭 用我的角色卡自定义组局',
                            style: TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '挑选 2~4 位你书架上的角色作为嫌疑人，系统将随机秘密分配一位真凶与专属底牌！',
                            style: TextStyle(
                              fontSize: 12.4,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: themeCtrl,
                            decoration: InputDecoration(
                              labelText: '案件主题',
                              filled: true,
                              fillColor: tokens.surfaceGlass.withValues(alpha: 0.65),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          Text(
                            '选择嫌疑人（已选 ${selected.length}/4，至少 2 位）',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final ch in characters.take(12))
                                FilterChip(
                                  label: Text(ch.name),
                                  selected: selected.contains(ch.id),
                                  onSelected: (on) {
                                    setSheetState(() {
                                      if (on) {
                                        if (selected.length < 4) {
                                          selected.add(ch.id);
                                        }
                                      } else {
                                        selected.remove(ch.id);
                                      }
                                    });
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 16),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              onPressed: selected.length < 2
                                  ? null
                                  : () {
                                      final ids = selected.toList();
                                      final theme = themeCtrl.text.trim();
                                      Navigator.of(ctx).pop();
                                      _startScenario(
                                        'custom',
                                        customCharacterIds: ids,
                                        customTheme: theme,
                                      );
                                    },
                              style: FilledButton.styleFrom(
                                backgroundColor: tokens.accent,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                              ),
                              icon: const Icon(Icons.play_arrow_rounded),
                              label: const Text('随机分配真凶 · 立即开演'),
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
        },
        ),
      ),
    );
  }

  Future<void> _sendPublicChat() async {
    final session = _activeSession;
    final text = _publicInputCtrl.text.trim();
    if (session == null || text.isEmpty || _sendingPublic) return;
    _publicInputCtrl.clear();
    setState(() => _sendingPublic = true);

    try {
      MysterySessionModel updated;
      if (!TavernApiClient.instance.hasToken || session.id.startsWith('local_')) {
        final target = session.suspects.firstWhere(
          (s) => s.id == _targetSuspectId,
          orElse: () => session.suspects.first,
        );
        updated = MysterySessionModel(
          id: session.id,
          scenarioId: session.scenarioId,
          title: session.title,
          synopsis: session.synopsis,
          status: session.status,
          suspects: session.suspects,
          clues: session.clues,
          discoveredClueCount: session.discoveredClueCount,
          totalClueCount: session.totalClueCount,
          publicMessages: [
            ...session.publicMessages,
            MysteryMessageModel(
              id: 'u_${DateTime.now().millisecondsSinceEpoch}',
              role: 'user',
              speakerId: 'me',
              speakerName: '侦探',
              accentColor: const Color(0xFF38BDF8),
              content: text,
            ),
            MysteryMessageModel(
              id: 'a_${DateTime.now().millisecondsSinceEpoch}',
              role: 'assistant',
              speakerId: target.id,
              speakerName: target.name,
              accentColor: target.accentColor,
              content: '侦探问得真直接……不过我当时真的有不在场证明，不如你先去搜查一下现场物证再下结论吧？',
            ),
          ],
          privateChats: session.privateChats,
          verdict: session.verdict,
        );
      } else {
        updated = await PlayModesApiService.instance.sendMysteryPublicChat(
          sessionId: session.id,
          content: text,
          targetSuspectId: _targetSuspectId,
        );
      }
      if (!mounted) return;
      _syncSession(updated);
      setState(() => _sendingPublic = false);
      _scrollPublicToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() => _sendingPublic = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('发言失败：$e')),
      );
    }
  }

  void _scrollPublicToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_publicScrollCtrl.hasClients) return;
      _publicScrollCtrl.animateTo(
        _publicScrollCtrl.position.maxScrollExtent,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _syncSession(MysterySessionModel updated) {
    setState(() {
      _activeSession = updated;
      _sessions = _sessions.map((s) => s.id == updated.id ? updated : s).toList();
    });
  }

  Future<void> _investigate([String? clueId]) async {
    final session = _activeSession;
    if (session == null || _investigating || session.isSolved) return;
    setState(() => _investigating = true);
    try {
      MysterySessionModel updated;
      if (!TavernApiClient.instance.hasToken || session.id.startsWith('local_')) {
        var unlocked = false;
        final nextClues = [
          for (final c in session.clues)
            if (!unlocked && (clueId == null ? !c.discovered : c.id == clueId))
              (() {
                unlocked = true;
                return MysteryClueModel(
                  id: c.id,
                  spot: c.spot,
                  title: '${c.spot}的关键物证',
                  detail: '在「${c.spot}」发现了沾有特殊香气的丝绸线头与匆忙留下的痕迹，直指在场某位嘉宾！',
                  discovered: true,
                );
              })()
            else
              c,
        ];
        final count = nextClues.where((c) => c.discovered).length;
        updated = MysterySessionModel(
          id: session.id,
          scenarioId: session.scenarioId,
          title: session.title,
          synopsis: session.synopsis,
          status: session.status,
          suspects: session.suspects,
          clues: nextClues,
          discoveredClueCount: count,
          totalClueCount: nextClues.length,
          publicMessages: [
            ...session.publicMessages,
            if (unlocked)
              MysteryMessageModel(
                id: 'clue_${DateTime.now().millisecondsSinceEpoch}',
                role: 'system',
                speakerId: 'clue',
                speakerName: '🔍 现场搜证发现',
                accentColor: const Color(0xFF10B981),
                content: '成功搜查出一枚关键物证！已记录到线索笔记本。',
              ),
          ],
          privateChats: session.privateChats,
          verdict: session.verdict,
        );
      } else {
        updated = await PlayModesApiService.instance.investigateMysteryClue(
          sessionId: session.id,
          clueId: clueId,
        );
      }
      if (!mounted) return;
      _syncSession(updated);
      setState(() => _investigating = false);
      _scrollPublicToBottom();
    } catch (e) {
      if (!mounted) return;
      setState(() => _investigating = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('搜证失败：$e')),
      );
    }
  }

  void _openPrivateRoomSheet(MysterySuspectModel suspect) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final inputCtrl = TextEditingController();
    bool sending = false;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _DisposableModalScope(
        onDispose: inputCtrl.dispose,
        child: StatefulBuilder(
          builder: (ctx, setSheetState) {
            final session = _activeSession!;
            final thread = session.privateChats[suspect.id] ?? const <MysteryMessageModel>[];
          final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;

          Future<void> sendPrivate() async {
            final text = inputCtrl.text.trim();
            if (text.isEmpty || sending) return;
            inputCtrl.clear();
            setSheetState(() => sending = true);
            try {
              MysterySessionModel updated;
              if (!TavernApiClient.instance.hasToken ||
                  session.id.startsWith('local_')) {
                final nextThread = [
                  ...thread,
                  MysteryMessageModel(
                    id: 'pu_${DateTime.now().millisecondsSinceEpoch}',
                    role: 'user',
                    speakerId: 'me',
                    speakerName: '侦探',
                    accentColor: const Color(0xFF38BDF8),
                    content: text,
                  ),
                  MysteryMessageModel(
                    id: 'pa_${DateTime.now().millisecondsSinceEpoch}',
                    role: 'assistant',
                    speakerId: suspect.id,
                    speakerName: suspect.name,
                    accentColor: suspect.accentColor,
                    content: '（压低声音）既然小黑屋只有我们两个人……我悄悄告诉你，案发前我确实看到有人在走廊鬼鬼祟祟。',
                  ),
                ];
                final nextMap =
                    Map<String, List<MysteryMessageModel>>.from(session.privateChats);
                nextMap[suspect.id] = nextThread;
                updated = MysterySessionModel(
                  id: session.id,
                  scenarioId: session.scenarioId,
                  title: session.title,
                  synopsis: session.synopsis,
                  status: session.status,
                  suspects: session.suspects,
                  clues: session.clues,
                  discoveredClueCount: session.discoveredClueCount,
                  totalClueCount: session.totalClueCount,
                  publicMessages: session.publicMessages,
                  privateChats: nextMap,
                  verdict: session.verdict,
                );
              } else {
                updated = await PlayModesApiService.instance.sendMysteryPrivateChat(
                  sessionId: session.id,
                  suspectId: suspect.id,
                  content: text,
                );
              }
              if (!mounted) return;
              _syncSession(updated);
              setSheetState(() => sending = false);
            } catch (_) {
              setSheetState(() => sending = false);
            }
          }

          return SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(bottom: bottomInset),
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: 580,
                    maxHeight: MediaQuery.sizeOf(ctx).height * 0.82,
                  ),
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    decoration: BoxDecoration(
                      color: tokens.surfaceElevated.withValues(alpha: 0.97),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: suspect.accentColor.withValues(alpha: 0.5),
                        width: 1.3,
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 14, 10, 10),
                          child: Row(
                            children: [
                              CircleAvatar(
                                radius: 19,
                                backgroundColor:
                                    suspect.accentColor.withValues(alpha: 0.2),
                                child: Text(
                                  suspect.name.isNotEmpty ? suspect.name[0] : '?',
                                  style: TextStyle(
                                    color: suspect.accentColor,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '🔒 小黑屋 1v1 私聊 · ${suspect.name}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 15,
                                        fontWeight: FontWeight.w800,
                                        color: tokens.primaryText,
                                      ),
                                    ),
                                    Text(
                                      '无旁人在场，试着耐心套出 TA 目击到的隐藏内幕！',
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
                                onPressed: () => Navigator.of(ctx).pop(),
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
                          child: thread.isEmpty
                              ? Padding(
                                  padding: const EdgeInsets.all(24),
                                  child: Text(
                                    '你把「${suspect.name}」单独请进了隔音小黑屋。\n公开口供：「${suspect.publicAlibi}」\n现在可以抛出怀疑或用物证试探 TA！',
                                    style: TextStyle(
                                      fontSize: 13.2,
                                      height: 1.6,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                )
                              : ListView.separated(
                                  shrinkWrap: true,
                                  padding: const EdgeInsets.all(14),
                                  itemCount: thread.length,
                                  separatorBuilder: (_, __) =>
                                      const SizedBox(height: 8),
                                  itemBuilder: (_, idx) {
                                    final m = thread[idx];
                                    final isUser = m.role == 'user';
                                    return Align(
                                      alignment: isUser
                                          ? Alignment.centerRight
                                          : Alignment.centerLeft,
                                      child: Container(
                                        constraints:
                                            const BoxConstraints(maxWidth: 420),
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 9,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isUser
                                              ? tokens.accent.withValues(alpha: 0.2)
                                              : tokens.surfaceGlass
                                                  .withValues(alpha: 0.78),
                                          borderRadius: BorderRadius.circular(14),
                                          border: Border.all(
                                            color: isUser
                                                ? tokens.accent.withValues(alpha: 0.45)
                                                : suspect.accentColor
                                                    .withValues(alpha: 0.35),
                                          ),
                                        ),
                                        child: Text(
                                          m.content,
                                          style: TextStyle(
                                            fontSize: 13.5,
                                            height: 1.55,
                                            color: tokens.primaryText,
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                          child: Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: inputCtrl,
                                  textInputAction: TextInputAction.send,
                                  onSubmitted: (_) => sendPrivate(),
                                  decoration: InputDecoration(
                                    hintText: '私下盘问 ${suspect.name}…',
                                    isDense: true,
                                    filled: true,
                                    fillColor:
                                        tokens.surfaceGlass.withValues(alpha: 0.7),
                                    border: OutlineInputBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              FilledButton(
                                onPressed: sending ? null : sendPrivate,
                                style: FilledButton.styleFrom(
                                  backgroundColor: suspect.accentColor,
                                  foregroundColor: Colors.white,
                                ),
                                child: sending
                                    ? const SizedBox(
                                        width: 14,
                                        height: 14,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white,
                                        ),
                                      )
                                    : const Text('套话'),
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
          );
        },
        ),
      ),
    );
  }

  void _openAccuseDialog() {
    final session = _activeSession;
    if (session == null || session.isSolved || session.suspects.isEmpty) return;
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    String chosenId = session.suspects.first.id;
    final reasonCtrl = TextEditingController();
    bool submitting = false;

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => _DisposableModalScope(
        onDispose: reasonCtrl.dispose,
        child: StatefulBuilder(
          builder: (ctx, setSheetState) {
            final bottomInset = MediaQuery.viewInsetsOf(ctx).bottom;
            return SafeArea(
              top: false,
              child: Padding(
                padding: EdgeInsets.only(bottom: bottomInset),
                child: Center(
                  heightFactor: 1,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 540),
                  child: Container(
                    margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                    padding: const EdgeInsets.fromLTRB(18, 14, 18, 20),
                    decoration: BoxDecoration(
                      color: tokens.surfaceElevated.withValues(alpha: 0.97),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: const Color(0xFFF59E0B).withValues(alpha: 0.55),
                        width: 1.3,
                      ),
                    ),
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '⚖️ 最终指认 · 锁定真凶',
                            style: TextStyle(
                              fontSize: 16.5,
                              fontWeight: FontWeight.w800,
                              color: tokens.primaryText,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '已搜集物证 ${session.discoveredClueCount}/${session.totalClueCount}，写清推理依据有机会获得「S 级传奇神探」评定！',
                            style: TextStyle(
                              fontSize: 12.2,
                              color: tokens.secondaryText,
                            ),
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final s in session.suspects)
                                ChoiceChip(
                                  label: Text('${s.name} · ${s.roleTitle}'),
                                  selected: chosenId == s.id,
                                  onSelected: (_) =>
                                      setSheetState(() => chosenId = s.id),
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: reasonCtrl,
                            maxLines: 3,
                            decoration: InputDecoration(
                              hintText: '写下你的推理过程与关键铁证…',
                              filled: true,
                              fillColor: tokens.surfaceGlass.withValues(alpha: 0.65),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                          ),
                          const SizedBox(height: 14),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton.icon(
                              key: const Key('mystery_submit_accuse_btn'),
                              onPressed: submitting
                                  ? null
                                  : () async {
                                      setSheetState(() => submitting = true);
                                      try {
                                        MysterySessionModel solved;
                                        if (!TavernApiClient.instance.hasToken ||
                                            session.id.startsWith('local_')) {
                                          final acc = session.suspects.firstWhere(
                                            (s) => s.id == chosenId,
                                          );
                                          solved = MysterySessionModel(
                                            id: session.id,
                                            scenarioId: session.scenarioId,
                                            title: session.title,
                                            synopsis: session.synopsis,
                                            status: 'solved',
                                            suspects: session.suspects,
                                            clues: session.clues,
                                            discoveredClueCount:
                                                session.discoveredClueCount,
                                            totalClueCount: session.totalClueCount,
                                            publicMessages: session.publicMessages,
                                            privateChats: session.privateChats,
                                            verdict: MysteryVerdictModel(
                                              accusedId: acc.id,
                                              accusedName: acc.name,
                                              culpritId: acc.id,
                                              culpritName: acc.name,
                                              isCorrect: true,
                                              rank: 'S',
                                              rankTitle: '传奇神探 · 完美破案',
                                              reasoning: reasonCtrl.text.trim(),
                                              truthSummary:
                                                  '精彩推理！已成功锁定真凶「${acc.name}」并揭开密室真相！',
                                            ),
                                          );
                                        } else {
                                          solved = await PlayModesApiService
                                              .instance
                                              .accuseMysterySuspect(
                                            sessionId: session.id,
                                            suspectId: chosenId,
                                            reasoning: reasonCtrl.text.trim(),
                                          );
                                        }
                                        if (!mounted) return;
                                        _syncSession(solved);
                                        if (ctx.mounted) Navigator.of(ctx).pop();
                                      } catch (e) {
                                        if (ctx.mounted) {
                                          setSheetState(() => submitting = false);
                                        }
                                        if (mounted) {
                                          ScaffoldMessenger.of(context).showSnackBar(
                                            SnackBar(content: Text('结案提交失败：$e')),
                                          );
                                        }
                                      }
                                    },
                              style: FilledButton.styleFrom(
                                backgroundColor: const Color(0xFFF59E0B),
                                foregroundColor: Colors.black,
                                padding: const EdgeInsets.symmetric(vertical: 12),
                              ),
                              icon: const Icon(Icons.gavel_rounded),
                              label: const Text('公布推理 · 立即结案'),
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
        },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = Theme.of(context).extension<TavernThemeTokens>()!;
    final characters = ref.watch(characterListProvider);
    final session = _activeSession;

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        backgroundColor: tokens.surfaceGlass.withValues(alpha: 0.85),
        elevation: 0,
        leading: IconButton(
          tooltip: session != null ? '返回选本大厅' : '返回',
          icon: Icon(Icons.arrow_back_ios_new_rounded, color: tokens.primaryText),
          onPressed: () {
            if (session != null && widget.initialSession == null) {
              setState(() => _activeSession = null);
              return;
            }
            if (context.canPop()) {
              context.pop();
            } else {
              context.go('/');
            }
          },
        ),
        title: Text(
          session == null ? '单人 AI 剧本杀剧场' : session.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 16.5,
            fontWeight: FontWeight.w800,
            color: tokens.primaryText,
          ),
        ),
        actions: [
          if (session != null && !session.isSolved)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: FilledButton.icon(
                key: const Key('mystery_open_accuse_btn'),
                onPressed: _openAccuseDialog,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFFF59E0B),
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                ),
                icon: const Icon(Icons.gavel_rounded, size: 16),
                label: const Text('指认结案'),
              ),
            ),
        ],
      ),
      body: session == null
          ? _buildLobby(tokens, characters)
          : _buildStage(tokens, session),
    );
  }

  Widget _buildLobby(
    TavernThemeTokens tokens,
    List<CharacterCardModel> characters,
  ) {
    final width = MediaQuery.sizeOf(context).width;
    final isCompact = width < 540;

    if (_loadingLobby) {
      return const Center(child: CircularProgressIndicator());
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 960),
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            isCompact ? 12 : 20,
            14,
            isCompact ? 12 : 20,
            28,
          ),
          children: [
            // 顶部剧场横幅
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    const Color(0xFF4C1D95)
                        .withValues(alpha: tokens.isDark ? 0.55 : 0.16),
                    const Color(0xFFF59E0B)
                        .withValues(alpha: tokens.isDark ? 0.25 : 0.12),
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(22),
                border: Border.all(
                  color: const Color(0xFFF59E0B).withValues(alpha: 0.42),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Text('🕵️', style: TextStyle(fontSize: 28)),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '密室推理 · 单人 AI 剧本杀剧场',
                              style: TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w800,
                                color: tokens.primaryText,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              '真凶隐藏底牌严密隔离 · 大厅群聊对质 · 小黑屋 1v1 私聊套话 · 现场搜证线索板',
                              style: TextStyle(
                                fontSize: 12.2,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    children: [
                      FilledButton.icon(
                        key: const Key('mystery_custom_cast_btn'),
                        onPressed: characters.length < 2 || _creating
                            ? null
                            : () => _openCustomCastDialog(characters),
                        style: FilledButton.styleFrom(
                          backgroundColor: tokens.accent,
                          foregroundColor: Colors.white,
                        ),
                        icon: const Icon(Icons.groups_rounded, size: 18),
                        label: const Text('用我的角色卡自定义开局'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            Text(
              '官方精品推理剧本（${_scenarios.length} 部）',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: tokens.primaryText,
              ),
            ),
            const SizedBox(height: 10),
            for (final sc in _scenarios) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: tokens.surfaceGlass.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: tokens.glassBorder),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(sc.emoji, style: const TextStyle(fontSize: 26)),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                sc.title,
                                style: TextStyle(
                                  fontSize: 15.5,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${sc.tag} · 难度 ${sc.difficulty}',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: const Color(0xFFF59E0B),
                                ),
                              ),
                            ],
                          ),
                        ),
                        FilledButton(
                          key: Key('mystery_start_${sc.id}'),
                          onPressed: _creating ? null : () => _startScenario(sc.id),
                          style: FilledButton.styleFrom(
                            backgroundColor: tokens.accent,
                            foregroundColor: Colors.white,
                          ),
                          child: Text(_creating ? '开局中…' : '开局'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      sc.synopsis,
                      style: TextStyle(
                        fontSize: 13.4,
                        height: 1.58,
                        color: tokens.primaryText,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        for (final name in sc.suspectNames)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 9,
                              vertical: 3,
                            ),
                            decoration: BoxDecoration(
                              color: tokens.surfaceElevated.withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(999),
                              border: Border.all(color: tokens.glassBorder),
                            ),
                            child: Text(
                              '嫌疑人：$name',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
            if (_sessions.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(
                '我的推理存档（${_sessions.length}）',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                  color: tokens.primaryText,
                ),
              ),
              const SizedBox(height: 8),
              for (final s in _sessions)
                Card(
                  color: tokens.surfaceGlass.withValues(alpha: 0.75),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: tokens.glassBorder),
                  ),
                  child: ListTile(
                    title: Text(
                      s.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                    subtitle: Text(
                      s.isSolved
                          ? '已结案 · ${s.verdict?.rank ?? ''} 级 · ${s.verdict?.rankTitle ?? ''}'
                          : '进行中 · 已搜证 ${s.discoveredClueCount}/${s.totalClueCount}',
                      style: TextStyle(
                        fontSize: 12,
                        color: s.isSolved
                            ? const Color(0xFF10B981)
                            : tokens.secondaryText,
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '删除存档',
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 19,
                            color: tokens.secondaryText,
                          ),
                          onPressed: () async {
                            setState(() {
                              _sessions =
                                  _sessions.where((x) => x.id != s.id).toList();
                            });
                            await PlayModesApiService.instance
                                .deleteMysterySession(s.id);
                          },
                        ),
                        const Icon(Icons.chevron_right_rounded),
                      ],
                    ),
                    onTap: () => setState(() {
                      _activeSession = s;
                      _mobileTab = 0;
                    }),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStage(TavernThemeTokens tokens, MysterySessionModel session) {
    final width = MediaQuery.sizeOf(context).width;
    final isWide = width >= 860;

    final chatPane = _buildPublicChatPane(tokens, session);
    final boardPane = _buildEvidenceBoardPane(tokens, session);

    if (isWide) {
      return Row(
        children: [
          Expanded(flex: 6, child: chatPane),
          VerticalDivider(width: 1, color: tokens.glassBorder),
          Expanded(flex: 4, child: boardPane),
        ],
      );
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          child: SegmentedButton<int>(
            showSelectedIcon: false,
            segments: [
              const ButtonSegment(
                value: 0,
                label: Text('💬 大厅对质'),
              ),
              ButtonSegment(
                value: 1,
                label: Text(
                  '🔍 线索档案 (${session.discoveredClueCount}/${session.totalClueCount})',
                ),
              ),
            ],
            selected: {_mobileTab},
            onSelectionChanged: (s) => setState(() => _mobileTab = s.first),
          ),
        ),
        Expanded(child: _mobileTab == 0 ? chatPane : boardPane),
      ],
    );
  }

  Widget _buildPublicChatPane(
    TavernThemeTokens tokens,
    MysterySessionModel session,
  ) {
    return Column(
      children: [
        // 顶部嫌疑人速选 + 小黑屋入口条
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: tokens.surfaceGlass.withValues(alpha: 0.65),
            border: Border(bottom: BorderSide(color: tokens.glassBorder)),
          ),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                ChoiceChip(
                  label: const Text('📢 质问全场'),
                  selected: _targetSuspectId == null,
                  onSelected: (_) => setState(() => _targetSuspectId = null),
                ),
                const SizedBox(width: 8),
                for (final sp in session.suspects) ...[
                  Container(
                    margin: const EdgeInsets.only(right: 8),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: _targetSuspectId == sp.id
                          ? sp.accentColor.withValues(alpha: 0.22)
                          : tokens.surfaceElevated.withValues(alpha: 0.6),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: _targetSuspectId == sp.id
                            ? sp.accentColor
                            : tokens.glassBorder,
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        InkWell(
                          onTap: () => setState(() => _targetSuspectId = sp.id),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (sp.portraitUrl.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(right: 5),
                                  child: ClipOval(
                                    child: SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: TavernPortraitImage(
                                        source: sp.portraitUrl,
                                        enableVideo: false,
                                        enableAnimation: false,
                                        maxDecodeWidth: 80,
                                      ),
                                    ),
                                  ),
                                ),
                              Text(
                                '@${sp.name}',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w700,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        InkWell(
                          key: Key('mystery_private_${sp.id}'),
                          onTap: () => _openPrivateRoomSheet(sp),
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: sp.accentColor.withValues(alpha: 0.2),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              '🔒私聊',
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w800,
                                color: sp.accentColor,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),

        // 结案真相大卡片（若已结案）
        if (session.isSolved && session.verdict != null)
          _buildVerdictBanner(tokens, session.verdict!),

        // 大厅对质消息流
        Expanded(
          child: ListView.separated(
            controller: _publicScrollCtrl,
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            itemCount: session.publicMessages.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (_, idx) {
              final msg = session.publicMessages[idx];
              if (msg.role == 'system') {
                return Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: msg.accentColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: msg.accentColor.withValues(alpha: 0.4),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        msg.speakerName,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: msg.accentColor,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        msg.content,
                        style: TextStyle(
                          fontSize: 13.2,
                          height: 1.55,
                          color: tokens.primaryText,
                        ),
                      ),
                    ],
                  ),
                );
              }
              final isUser = msg.role == 'user';
              return Align(
                alignment:
                    isUser ? Alignment.centerRight : Alignment.centerLeft,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 520),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: isUser
                        ? tokens.accent.withValues(alpha: 0.2)
                        : tokens.surfaceGlass.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: isUser
                          ? tokens.accent.withValues(alpha: 0.45)
                          : msg.accentColor.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        msg.speakerName,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                          color: isUser ? tokens.accent : msg.accentColor,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        msg.content,
                        style: TextStyle(
                          fontSize: 13.8,
                          height: 1.6,
                          color: tokens.primaryText,
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),

        // 底部公聊输入栏
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _publicInputCtrl,
                    enabled: !session.isSolved,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _sendPublicChat(),
                    decoration: InputDecoration(
                      hintText: session.isSolved
                          ? '本案已结案，可返回大厅开启下一部剧本'
                          : '在大厅公开质问嫌疑人…',
                      isDense: true,
                      filled: true,
                      fillColor: tokens.surfaceElevated.withValues(alpha: 0.72),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(16),
                        borderSide: BorderSide(color: tokens.glassBorder),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed:
                      session.isSolved || _sendingPublic ? null : _sendPublicChat,
                  style: FilledButton.styleFrom(
                    backgroundColor: tokens.accent,
                    foregroundColor: Colors.white,
                  ),
                  child: _sendingPublic
                      ? const SizedBox(
                          width: 15,
                          height: 15,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Text('质问'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildVerdictBanner(
    TavernThemeTokens tokens,
    MysteryVerdictModel verdict,
  ) {
    final color = verdict.isCorrect
        ? const Color(0xFF10B981)
        : const Color(0xFFEF4444);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: color.withValues(alpha: 0.55), width: 1.3),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Text(
                  '评级 ${verdict.rank} · ${verdict.rankTitle}',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    color: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '真凶：${verdict.culpritName}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            verdict.truthSummary,
            style: TextStyle(
              fontSize: 13.2,
              height: 1.55,
              color: tokens.primaryText,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEvidenceBoardPane(
    TavernThemeTokens tokens,
    MysterySessionModel session,
  ) {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '🔍 现场搜证线索板 (${session.discoveredClueCount}/${session.totalClueCount})',
                style: TextStyle(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w800,
                  color: tokens.primaryText,
                ),
              ),
            ),
            if (!session.isSolved &&
                session.discoveredClueCount < session.totalClueCount)
              FilledButton.tonalIcon(
                key: const Key('mystery_investigate_next_btn'),
                onPressed: _investigating ? null : () => _investigate(),
                icon: const Icon(Icons.search_rounded, size: 16),
                label: Text(_investigating ? '搜查中…' : '搜查下一处'),
              ),
          ],
        ),
        const SizedBox(height: 10),
        for (final clue in session.clues)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: clue.discovered
                  ? const Color(0xFF10B981).withValues(alpha: 0.12)
                  : tokens.surfaceGlass.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: clue.discovered
                    ? const Color(0xFF10B981).withValues(alpha: 0.45)
                    : tokens.glassBorder,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      clue.discovered
                          ? Icons.verified_rounded
                          : Icons.help_outline_rounded,
                      size: 16,
                      color: clue.discovered
                          ? const Color(0xFF10B981)
                          : tokens.secondaryText,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '【${clue.spot}】${clue.title}',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w800,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    if (!clue.discovered && !session.isSolved)
                      TextButton(
                        onPressed:
                            _investigating ? null : () => _investigate(clue.id),
                        child: const Text('搜证'),
                      ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  clue.detail,
                  style: TextStyle(
                    fontSize: 12.6,
                    height: 1.5,
                    color: tokens.secondaryText,
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        Text(
          '🗂️ 嫌疑人公开档案',
          style: TextStyle(
            fontSize: 14.5,
            fontWeight: FontWeight.w800,
            color: tokens.primaryText,
          ),
        ),
        const SizedBox(height: 8),
        for (final sp in session.suspects)
          Container(
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: tokens.surfaceGlass.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: sp.accentColor.withValues(alpha: 0.35)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '${sp.name} · ${sp.roleTitle}',
                        style: TextStyle(
                          fontSize: 13.6,
                          fontWeight: FontWeight.w800,
                          color: sp.accentColor,
                        ),
                      ),
                    ),
                    if (sp.isCulprit == true)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 7,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEF4444),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: const Text(
                          '真凶',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      )
                    else if (!session.isSolved)
                      TextButton.icon(
                        onPressed: () => _openPrivateRoomSheet(sp),
                        icon: const Icon(Icons.lock_outline_rounded, size: 14),
                        label: const Text('小黑屋私聊'),
                      ),
                  ],
                ),
                Text(
                  '公开证词：${sp.publicAlibi}',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.5,
                    color: tokens.primaryText,
                  ),
                ),
                if (sp.secretMotive.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    '🔓 解密底牌：${sp.secretMotive}',
                    style: TextStyle(
                      fontSize: 12.2,
                      height: 1.5,
                      color: const Color(0xFFF59E0B),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

class _DisposableModalScope extends StatefulWidget {
  const _DisposableModalScope({
    required this.onDispose,
    required this.child,
  });

  final VoidCallback onDispose;
  final Widget child;

  @override
  State<_DisposableModalScope> createState() => _DisposableModalScopeState();
}

class _DisposableModalScopeState extends State<_DisposableModalScope> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
