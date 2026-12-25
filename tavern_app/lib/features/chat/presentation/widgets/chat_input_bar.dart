import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../../core/layout/tavern_adaptive_metrics.dart';
import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/audio/voice_service.dart';
import '../../../../core/theme/tavern_theme.dart';
import '../../domain/chat_message.dart';
import '../../../play_modes/presentation/trpg_dice_and_event_sheet.dart';
import '../../../plugins/domain/tavern_plugin.dart';
import 'chat_chronicle_and_gifts_sheets.dart';
import 'chat_delights_sheets.dart';
import 'chat_inspiration_and_lore_sheets.dart';

/// 按账号和角色隔离的聊天草稿存储（内存即时同步 + SharedPreferences 300ms 防抖异步持久化）
class ChatDraftStore {
  ChatDraftStore._();

  static final ChatDraftStore instance = ChatDraftStore._();
  static const String _keyPrefix = 'tavern_chat_draft_';

  SharedPreferences? _prefs;
  final Map<String, String> _memory = <String, String>{};
  final Map<String, Timer> _timers = <String, Timer>{};

  String _storageKey(String key) => '$_keyPrefix$key';

  Future<SharedPreferences?> _loadPrefs() async {
    if (_prefs != null) return _prefs;
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (_) {
      // 测试环境或插件不可用时优雅降级为纯内存
    }
    return _prefs;
  }

  int _epoch = 0;
  Future<void> _pendingWrites = Future.value();
  final ValueNotifier<int> _cleared = ValueNotifier<int>(0);

  Future<String> read(String key) async {
    final normalized = key.trim();
    if (normalized.isEmpty) return '';
    final cached = _memory[normalized];
    if (cached != null) return cached;
    final epoch = _epoch;
    await _pendingWrites;
    final prefs = await _loadPrefs();
    if (epoch != _epoch) return '';
    return _memory.putIfAbsent(
      normalized,
      () => prefs?.getString(_storageKey(normalized)) ?? '',
    );
  }

  // 串行落盘。登出先使排队中的写入失效，再清除已经提交的写入。
  Future<void> _enqueue(Future<void> Function(SharedPreferences) action) {
    return _pendingWrites = _pendingWrites.then((_) async {
      final prefs = await _loadPrefs();
      if (prefs != null) await action(prefs);
    }).catchError((Object error) {
      debugPrint('聊天草稿存储失败：$error');
    });
  }

  Future<void> _persist(String key, String value) {
    final epoch = _epoch;
    return _enqueue((prefs) async {
      if (epoch != _epoch || _memory[key] != value) return;
      if (value.isEmpty) {
        await prefs.remove(_storageKey(key));
      } else {
        await prefs.setString(_storageKey(key), value);
      }
    });
  }

  void writeDebounced(String key, String value) {
    key = key.trim();
    if (key.isEmpty) return;
    _memory[key] = value;
    _timers.remove(key)?.cancel();
    _timers[key] = Timer(const Duration(milliseconds: 300), () {
      _timers.remove(key);
      unawaited(_persist(key, value));
    });
  }

  void flushImmediately(String key, String value) {
    key = key.trim();
    if (key.isEmpty) return;
    _timers.remove(key)?.cancel();
    _memory[key] = value;
    unawaited(_persist(key, value));
  }

  Future<void> remove(String key) async {
    key = key.trim();
    if (key.isEmpty) return;
    _timers.remove(key)?.cancel();
    _memory[key] = '';
    await _persist(key, '');
  }

  Future<void> clearAll() {
    _resetMemory();
    _cleared.value++;
    return _enqueue((prefs) async {
      final keys = prefs.getKeys().where((key) => key.startsWith(_keyPrefix));
      await Future.wait(keys.map(prefs.remove));
    });
  }

  void _resetMemory() {
    _epoch++;
    for (final timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _memory.clear();
  }

  @visibleForTesting
  void resetForTest() {
    _resetMemory();
    _prefs = null;
  }
}

/// 底部悬浮毛玻璃胶囊输入栏（支持文字 RP 快捷符号 + 语音录制发送双模式）
class ChatInputBar extends StatefulWidget {
  static Future<void> clearAllDrafts() async {
    await ChatDraftStore.instance.clearAll();
  }

  const ChatInputBar({
    super.key,
    required this.isGenerating,
    required this.accentColor,
    required this.blur,
    required this.onSend,
    required this.onSendVoice,
    required this.onStop,
    this.draftKey,
    this.characterId,
    this.characterName,
    this.recentContext = '',
    this.onFetchSuggestions,
    this.costEstimateListenable,
    this.onDraftChanged,
    this.directorWhisper = '',
    this.onDirectorWhisperChanged,
    this.bannedPhraseCount = 0,
    this.clicheWarningCount = 0,
    this.onOpenClicheRadar,
    this.onOpenAmbientStage,
    this.ambientBadgeText,
    this.onOpenChronicle,
    this.onTriggerLatestIllustration,
    this.onOpenPhonePeek,
    this.onOpenImpersonate,
    this.onContinueLatest,
    this.onStartNewChat,
    this.onOpenPlugins,
    this.pluginSlashCommands = const [],
    this.externalInputSeed,
  });

  final bool isGenerating;
  final Color accentColor;
  final double blur;
  /// 支持同步或异步返回发送结果：明确返回 `false` 时不清空输入框与草稿（P0-3 防丢稿）
  final FutureOr<dynamic> Function(String text) onSend;
  final void Function(int durationSec, String? filePath) onSendVoice;
  final VoidCallback onStop;
  final String? draftKey;
  final String? characterId;
  final String? characterName;
  final String recentContext;
  final Future<List<ReplySuggestionItem>> Function()? onFetchSuggestions;
  final ValueListenable<ChatCostEstimate?>? costEstimateListenable;
  final ValueChanged<String>? onDraftChanged;
  final String directorWhisper;
  final ValueChanged<String>? onDirectorWhisperChanged;
  final int bannedPhraseCount;
  final int clicheWarningCount;
  final VoidCallback? onOpenClicheRadar;
  final VoidCallback? onOpenAmbientStage;
  final String? ambientBadgeText;
  final VoidCallback? onOpenChronicle;
  final VoidCallback? onTriggerLatestIllustration;
  final VoidCallback? onOpenPhonePeek;
  final VoidCallback? onOpenImpersonate;
  final VoidCallback? onContinueLatest;
  final VoidCallback? onStartNewChat;
  final VoidCallback? onOpenPlugins;
  final List<PluginSlashCommand> pluginSlashCommands;
  final ValueNotifier<String?>? externalInputSeed;

  @override
  State<ChatInputBar> createState() => _ChatInputBarState();
}

class _ChatInputBarState extends State<ChatInputBar> {
  final TextEditingController _controller = TextEditingController();
  late final TextEditingController _whisperController =
      TextEditingController(text: widget.directorWhisper);
  late final FocusNode _focusNode = FocusNode(onKeyEvent: _handleInputKeyEvent);
  static const String _quickSymbolsPrefKey = 'moyu_chat_show_quick_symbols_v1';
  bool _showQuickSymbols = true;
  bool _forceQuickSymbolsInCompact = false;
  bool _showWhisperStrip = false;
  bool _isVoiceMode = false;
  bool _slashDismissed = false;
  String? _activeSlashQuery;

  List<_SlashCommandEntry> _buildSlashCommands() {
    final list = <_SlashCommandEntry>[
      _SlashCommandEntry(
        cmd: '/gift',
        emoji: '🎁',
        title: '随身行囊 · 角色赠礼',
        subtitle: '挑一件氛围小物或自定义礼物送给角色',
        onExecute: _openGiftSheet,
      ),
      if (widget.onOpenPhonePeek != null)
        _SlashCommandEntry(
          cmd: '/phone',
          emoji: '📱',
          title: '偷看 TA 的手机',
          subtitle: '查看虚拟私信、秘密搜索、备忘录与购物车，可一键引入剧情',
          onExecute: widget.onOpenPhonePeek!,
        ),
      if (widget.onOpenImpersonate != null)
        _SlashCommandEntry(
          cmd: '/impersonate',
          emoji: '🎭',
          title: 'AI 替身代写（玩家视角）',
          subtitle: '卡壳时按指定文风替你代写接戏动作与台词',
          onExecute: widget.onOpenImpersonate!,
        ),
      if (widget.onStartNewChat != null)
        _SlashCommandEntry(
          cmd: '/new',
          emoji: '🆕',
          title: '开启新聊天（同一张卡重开）',
          subtitle: '自动归档当前对话至历史世界线，从开场白开启全新故事',
          onExecute: widget.onStartNewChat!,
        ),
      if (widget.onContinueLatest != null)
        _SlashCommandEntry(
          cmd: '/continue',
          emoji: '✍️',
          title: '续写最新一段剧情',
          subtitle: '保留原文紧贴末尾无缝续写下文，支持一键撤销',
          onExecute: widget.onContinueLatest!,
        ),
      if (widget.onOpenChronicle != null)
        _SlashCommandEntry(
          cmd: '/recap',
          emoji: '📜',
          title: '剧目场记本与好感曲线',
          subtitle: '查看回合字数统计、好感走势、场次跳转与本场 CG',
          onExecute: widget.onOpenChronicle!,
        ),
      if (widget.onTriggerLatestIllustration != null)
        _SlashCommandEntry(
          cmd: '/cg',
          emoji: '🎨',
          title: '为最新剧情绘制插画 CG',
          subtitle: '自动提炼画面提示词并生图',
          onExecute: widget.onTriggerLatestIllustration!,
        ),
      if (widget.onDirectorWhisperChanged != null)
        _SlashCommandEntry(
          cmd: '/whisper',
          emoji: '🤫',
          title: '展开导演秘密纸条',
          subtitle: '暗中交代下一轮剧情走向，不污染聊天正文',
          onExecute: () => setState(() => _showWhisperStrip = true),
        ),
      if (widget.characterId != null && widget.characterId!.isNotEmpty)
        _SlashCommandEntry(
          cmd: '/spark',
          emoji: '⚡',
          title: '剧情破冰钩子',
          subtitle: '卡壳救场，一键抛出高张力剧情转折',
          onExecute: _openPlotSparkSheet,
        ),
      _SlashCommandEntry(
        cmd: '/dice',
        emoji: '🎲',
        title: '掷 TRPG 命运检定骰子',
        subtitle: '投掷 d20 / d100 检定并插入行动描述',
        onExecute: _openTrpgDiceSheet,
      ),
      _SlashCommandEntry(
        cmd: '/event',
        emoji: '🃏',
        title: '抽取随机剧情事件卡',
        subtitle: '随机生成突发事件推动故事展开',
        onExecute: _openTrpgEventSheet,
      ),
      if (widget.onOpenClicheRadar != null)
        _SlashCommandEntry(
          cmd: '/cliche',
          emoji: '🧹',
          title: '油腻套话雷达与禁词库',
          subtitle: '检测高频复读词并加入会话避雷清单',
          onExecute: widget.onOpenClicheRadar!,
        ),
      if (widget.onOpenAmbientStage != null)
        _SlashCommandEntry(
          cmd: '/ambient',
          emoji: '🎧',
          title: '氛围白噪音与天气粒子',
          subtitle: '调节雨声/壁炉/海浪声与剧情天气特效',
          onExecute: widget.onOpenAmbientStage!,
        ),
      if (widget.onOpenPlugins != null)
        _SlashCommandEntry(
          cmd: '/plugins',
          emoji: '🧩',
          title: '第三方插件与扩展中心',
          subtitle: '打开已安装的 SillyTavern 扩展面板与规则配置',
          onExecute: widget.onOpenPlugins!,
        ),
      for (final pCmd in widget.pluginSlashCommands)
        _SlashCommandEntry(
          cmd: pCmd.name,
          emoji: '⚡',
          title: pCmd.description,
          subtitle: pCmd.pluginName.isNotEmpty
              ? '来自插件「${pCmd.pluginName}」'
              : '第三方插件自定义指令',
          onExecute: () {
            final tpl = pCmd.template.isNotEmpty ? pCmd.template : pCmd.name;
            _controller.value = TextEditingValue(
              text: tpl,
              selection: TextSelection.collapsed(offset: tpl.length),
            );
            _focusNode.requestFocus();
          },
        ),
      _SlashCommandEntry(
        cmd: '/ooc',
        emoji: '💬',
        title: '插入 ((OOC)) 场外导演沟通',
        subtitle: '快捷填入 ((OOC: )) 模板并定位光标',
        onExecute: () {
          const tpl = '((OOC: ))';
          _controller.value = const TextEditingValue(
            text: tpl,
            selection: TextSelection.collapsed(offset: 7),
          );
          _focusNode.requestFocus();
        },
      ),
    ];
    final q = _activeSlashQuery;
    if (q == null || q.length <= 1) return list;
    final needle = q.toLowerCase();
    return list
        .where(
          (item) =>
              item.cmd.toLowerCase().contains(needle) ||
              item.title.toLowerCase().contains(needle.substring(1)),
        )
        .toList();
  }

  String? _extractSlashQuery(String raw) {
    if (_isVoiceMode || _slashDismissed) return null;
    if (!raw.startsWith('/') || raw.contains('\n') || raw.contains(' ')) {
      return null;
    }
    if (raw.length > 24) return null;
    return raw;
  }

  void _executeSlashCommand(_SlashCommandEntry entry) {
    HapticFeedback.selectionClick();
    _controller.clear();
    setState(() {
      _activeSlashQuery = null;
      _slashDismissed = false;
    });
    entry.onExecute();
  }

  void _openGiftSheet() {
    showTavernGiftSheet(
      context,
      characterName: widget.characterName ?? '旅伴',
      accentColor: widget.accentColor,
      onFillInput: (snippet) {
        _controller.value = TextEditingValue(
          text: snippet,
          selection: TextSelection.collapsed(offset: snippet.length),
        );
        _focusNode.requestFocus();
      },
      onSendDirectly: (snippet) {
        if (!widget.isGenerating) {
          unawaited(_submitText(snippet, clearInputIfMatch: false));
        }
      },
    );
  }

  void _openPlotSparkSheet() {
    if (widget.characterId == null || widget.characterId!.isEmpty) return;
    showPlotSparkSheet(
      context,
      characterId: widget.characterId!,
      characterName: widget.characterName ?? '旅伴',
      accentColor: widget.accentColor,
      recentContext: widget.recentContext,
      onFillInput: (snippet) {
        _controller.value = TextEditingValue(
          text: snippet,
          selection: TextSelection.collapsed(offset: snippet.length),
        );
        _focusNode.requestFocus();
      },
      onSendDirectly: (snippet) {
        if (!widget.isGenerating) {
          unawaited(_submitText(snippet, clearInputIfMatch: false));
        }
      },
      onUseAsWhisper: widget.onDirectorWhisperChanged == null
          ? null
          : (note) {
              _whisperController.text = note;
              widget.onDirectorWhisperChanged!(note);
              setState(() => _showWhisperStrip = true);
            },
    );
  }

  void _openTrpgDiceSheet() {
    showTrpgDiceSheet(
      context,
      accentColor: widget.accentColor,
      onInsertText: (snippet) {
        final cur = _controller.text;
        final joined = cur.trim().isEmpty ? snippet : '$cur\n$snippet';
        _controller.value = TextEditingValue(
          text: joined,
          selection: TextSelection.collapsed(offset: joined.length),
        );
        _focusNode.requestFocus();
      },
      onSendText: (snippet) {
        if (!widget.isGenerating) {
          unawaited(_submitText(snippet, clearInputIfMatch: false));
        }
      },
    );
  }

  void _openTrpgEventSheet() {
    showTrpgEventCardSheet(
      context,
      characterId: widget.characterId,
      recentContext: widget.recentContext,
      accentColor: widget.accentColor,
      onInsertText: (snippet) {
        final cur = _controller.text;
        final joined = cur.trim().isEmpty ? snippet : '$cur\n$snippet';
        _controller.value = TextEditingValue(
          text: joined,
          selection: TextSelection.collapsed(offset: joined.length),
        );
        _focusNode.requestFocus();
      },
      onSendText: (snippet) {
        if (!widget.isGenerating) {
          unawaited(_submitText(snippet, clearInputIfMatch: false));
        }
      },
    );
  }

  Future<void> _loadQuickSymbolsPref() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final saved = sp.getBool(_quickSymbolsPrefKey);
      if (saved != null && mounted && saved != _showQuickSymbols) {
        setState(() => _showQuickSymbols = saved);
      }
    } catch (_) {}
  }

  void _setShowQuickSymbols(bool show, {bool forceInCompact = false}) {
    setState(() {
      _showQuickSymbols = show;
      _forceQuickSymbolsInCompact = forceInCompact;
    });
    unawaited(() async {
      try {
        final sp = await SharedPreferences.getInstance();
        await sp.setBool(_quickSymbolsPrefKey, show);
      } catch (_) {}
    }());
  }

  bool _isTouchPrimaryEnv() {
    if (!mounted) {
      return defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.android;
    }
    return TavernAdaptiveMetrics.of(context).isTouchPrimary;
  }

  KeyEventResult _handleInputKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape &&
        _activeSlashQuery != null) {
      setState(() {
        _slashDismissed = true;
        _activeSlashQuery = null;
      });
      return KeyEventResult.handled;
    }
    final isEnter = event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    if (!isEnter) return KeyEventResult.ignored;

    final composing = _controller.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      return KeyEventResult.ignored;
    }

    if (_activeSlashQuery != null && !HardwareKeyboard.instance.isShiftPressed) {
      final matches = _buildSlashCommands();
      if (matches.isNotEmpty) {
        _executeSlashCommand(matches.first);
        return KeyEventResult.handled;
      }
    }

    final isTouchPrimary = _isTouchPrimaryEnv();
    final isShortcutSend = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;

    // 触控优先设备（iPad/Android 平板与手机）：普通 Enter 保持自然换行，外接实体键盘按 Ctrl/⌘+Enter 一键发送；
    // 键鼠桌面端：Enter 直接发送、Shift+Enter 换行。
    if (isTouchPrimary) {
      if (!isShortcutSend) {
        return KeyEventResult.ignored;
      }
    } else if (HardwareKeyboard.instance.isShiftPressed) {
      return KeyEventResult.ignored;
    }

    if (!widget.isGenerating) {
      _handleSubmit();
    }
    return KeyEventResult.handled;
  }

  bool _isRecording = false;
  bool _cancelOnRelease = false;
  int _recordSeconds = 0;
  Timer? _recordTimer;
  String? _loadedDraftKey;
  int _draftRevision = 0;
  bool _draftChanged = false;
  int _recordingEpoch = 0;
  bool _startingRecording = false;
  bool _isSubmitting = false;
  // 生成中停止按钮双保险防误触：发送后短暂宽限期 + 轻点预备确认态（3 秒自动复位）
  bool _inStopGracePeriod = false;
  bool _confirmStopArmed = false;
  Timer? _stopGraceTimer;
  Timer? _confirmStopResetTimer;
  static const Duration _stopGraceDuration = Duration(milliseconds: 800);
  static const Duration _stopConfirmWindow = Duration(seconds: 3);

  void _resetStopGuard({bool notify = true}) {
    _stopGraceTimer?.cancel();
    _stopGraceTimer = null;
    _confirmStopResetTimer?.cancel();
    _confirmStopResetTimer = null;
    _inStopGracePeriod = false;
    if (_confirmStopArmed) {
      if (notify && mounted) {
        setState(() => _confirmStopArmed = false);
      } else {
        _confirmStopArmed = false;
      }
    }
  }

  void _armPostStartGracePeriod() {
    _resetStopGuard(notify: false);
    _inStopGracePeriod = true;
    _stopGraceTimer = Timer(_stopGraceDuration, () {
      _stopGraceTimer = null;
      _inStopGracePeriod = false;
    });
  }

  void _handleStopTap() {
    if (!widget.isGenerating) return;
    // 刚点击发送瞬间按钮原地切换为停止态，忽略 800ms 内的惯性连点
    if (_inStopGracePeriod) return;
    if (!_confirmStopArmed) {
      HapticFeedback.selectionClick();
      setState(() => _confirmStopArmed = true);
      _confirmStopResetTimer?.cancel();
      _confirmStopResetTimer = Timer(_stopConfirmWindow, () {
        _confirmStopResetTimer = null;
        if (mounted && _confirmStopArmed) {
          setState(() => _confirmStopArmed = false);
        }
      });
      return;
    }
    _resetStopGuard(notify: true);
    HapticFeedback.mediumImpact();
    widget.onStop();
  }

  // 原生录音器为单例，旧页面的异步启动和取消必须先于下一次启动完成。
  static Future<void> _recorderIdle = Future.value();

  void _onExternalInputSeed() {
    final seed = widget.externalInputSeed?.value;
    if (seed == null || seed.isEmpty || !mounted) return;
    widget.externalInputSeed!.value = null;
    if (_isVoiceMode) {
      setState(() => _isVoiceMode = false);
    }
    _controller.value = TextEditingValue(
      text: seed,
      selection: TextSelection.collapsed(offset: seed.length),
    );
    _focusNode.requestFocus();
  }

  @override
  void initState() {
    super.initState();
    ChatDraftStore.instance._cleared.addListener(_clearInput);
    _controller.addListener(_onDraftChanged);
    widget.externalInputSeed?.addListener(_onExternalInputSeed);
    _loadDraft(widget.draftKey);
    unawaited(_loadQuickSymbolsPref());
  }

  @override
  void didUpdateWidget(covariant ChatInputBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.externalInputSeed != widget.externalInputSeed) {
      oldWidget.externalInputSeed?.removeListener(_onExternalInputSeed);
      widget.externalInputSeed?.addListener(_onExternalInputSeed);
    }
    if (!oldWidget.isGenerating && widget.isGenerating) {
      _armPostStartGracePeriod();
    } else if (oldWidget.isGenerating && !widget.isGenerating) {
      _resetStopGuard(notify: false);
    }
    if (oldWidget.directorWhisper != widget.directorWhisper &&
        _whisperController.text != widget.directorWhisper) {
      _whisperController.text = widget.directorWhisper;
      if (widget.directorWhisper.trim().isEmpty && _showWhisperStrip) {
        _showWhisperStrip = false;
      }
    }
    if (oldWidget.draftKey != widget.draftKey) {
      final oldKey = oldWidget.draftKey?.trim() ?? '';
      final newKey = widget.draftKey?.trim() ?? '';
      // 当会话加载完成后 draftKey 从 user::char 细化为 user::char::sessionId 时，
      // 属于同一房间升级，平滑继承当前已输入内容而不是清空输入框。
      if (oldKey.isNotEmpty && newKey.startsWith('$oldKey::')) {
        _loadedDraftKey = newKey;
        if (_controller.text.isNotEmpty) {
          _draftChanged = true;
          ChatDraftStore.instance.flushImmediately(newKey, _controller.text);
          unawaited(ChatDraftStore.instance.remove(oldKey));
        } else {
          _loadDraft(newKey, fallbackKey: oldKey);
        }
        return;
      }
      _flushDraft();
      _clearInput();
      _loadDraft(widget.draftKey);
    }
  }

  void _flushDraft() {
    final key = _loadedDraftKey;
    if (_draftChanged && key != null && key.isNotEmpty) {
      ChatDraftStore.instance.flushImmediately(key, _controller.text);
    }
    _draftChanged = false;
  }

  void _clearInput() {
    _cancelRecording();
    _draftRevision++;
    _draftChanged = false;
    _controller.removeListener(_onDraftChanged);
    _controller.value = TextEditingValue.empty;
    _controller.addListener(_onDraftChanged);
  }

  Future<void> _loadDraft(String? key, {String? fallbackKey}) async {
    final revision = ++_draftRevision;
    final normalized = key?.trim();
    _loadedDraftKey = normalized;
    if (normalized == null || normalized.isEmpty) return;

    var draft = await ChatDraftStore.instance.read(normalized);
    if (draft.isEmpty && fallbackKey != null && fallbackKey.trim().isNotEmpty) {
      draft = await ChatDraftStore.instance.read(fallbackKey.trim());
    }
    if (!mounted || revision != _draftRevision || _loadedDraftKey != normalized) return;
    if (_controller.text.isNotEmpty && draft.isEmpty) return;
    if (_controller.text == draft) return;

    _controller.removeListener(_onDraftChanged);
    _controller.value = TextEditingValue(
      text: draft,
      selection: TextSelection.collapsed(offset: draft.length),
    );
    _controller.addListener(_onDraftChanged);
  }

  void _onDraftChanged() {
    final text = _controller.text;
    if (!text.startsWith('/')) {
      _slashDismissed = false;
    }
    final nextSlash = _extractSlashQuery(text);
    if (nextSlash != _activeSlashQuery && mounted) {
      setState(() => _activeSlashQuery = nextSlash);
    }
    widget.onDraftChanged?.call(text);
    _draftRevision++;
    _draftChanged = true;
    final key = _loadedDraftKey;
    if (key == null || key.isEmpty) return;
    ChatDraftStore.instance.writeDebounced(key, text);
  }

  @override
  void dispose() {
    _stopGraceTimer?.cancel();
    _confirmStopResetTimer?.cancel();
    ChatDraftStore.instance._cleared.removeListener(_clearInput);
    _controller.removeListener(_onDraftChanged);
    widget.externalInputSeed?.removeListener(_onExternalInputSeed);
    _flushDraft();
    _cancelRecording();
    _controller.dispose();
    _whisperController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _quickReplies() async {
    final key = _loadedDraftKey;
    final epoch = ChatDraftStore.instance._epoch;
    bool isCurrentDraft() => key == _loadedDraftKey &&
        epoch == ChatDraftStore.instance._epoch;
    final api = TavernApiClient.instance;
    const path = '/api/quick-replies';
    try {
      final data = await api.getJson(path);
      if (!mounted || !isCurrentDraft()) return;
      final draft = _controller.text.trim();
      final action = await showDialog<({String kind, String value})>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('快捷回复'),
          children: [
            ListTile(
              leading: const Icon(Icons.add),
              title: const Text('保存输入框内容'),
              subtitle: draft.isEmpty ? const Text('先在聊天框写一句常用回复') : null,
              enabled: draft.isNotEmpty,
              onTap: () => Navigator.pop(ctx, (kind: 'save', value: draft)),
            ),
            for (final item in (data['items'] as List).whereType<Map>())
              ListTile(
                title: Text(item['content'] as String),
                onTap: () => Navigator.pop(ctx, (kind: 'insert', value: item['content'] as String)),
                trailing: IconButton(icon: const Icon(Icons.delete_outline), tooltip: '删除快捷回复',
                    onPressed: () => Navigator.pop(ctx, (kind: 'delete', value: item['id'] as String))),
              ),
          ],
        ),
      );
      if (!mounted || action == null || !isCurrentDraft()) return;
      if (action.kind == 'save') {
        await api.postJson(path, {'content': action.value});
      } else if (action.kind == 'delete') {
        await api.deleteJson('$path/${action.value}');
      } else {
        final old = _controller.value;
        final start = old.selection.isValid ? old.selection.start : old.text.length;
        final end = old.selection.isValid ? old.selection.end : start;
        _controller.value = TextEditingValue(
          text: old.text.replaceRange(start, end, action.value),
          selection: TextSelection.collapsed(offset: start + action.value.length),
        );
        _focusNode.requestFocus();
      }
    } catch (error) {
      if (mounted && isCurrentDraft()) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$error')));
      }
    }
  }

  void _openSuggestions() {
    final fetcher = widget.onFetchSuggestions;
    if (fetcher == null || widget.isGenerating) return;
    showReplySuggestionsDialog(
      context,
      characterName: widget.characterName ?? '旅伴',
      accentColor: widget.accentColor,
      onFetchSuggestions: fetcher,
      onFillInput: (text) {
        _controller.value = TextEditingValue(
          text: text,
          selection: TextSelection.collapsed(offset: text.length),
        );
        _focusNode.requestFocus();
      },
      onSendDirectly: (text) {
        if (widget.isGenerating || _isSubmitting) return;
        unawaited(_submitText(text, clearInputIfMatch: false));
      },
    );
  }

  void _insertWrapper(String prefix, String suffix) {
    final value = _controller.value;
    final text = value.text;
    final selection = value.selection;

    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final selected = text.substring(start, end);

    final newText =
        '${text.substring(0, start)}$prefix$selected$suffix${text.substring(end)}';
    final cursorOffset = start + prefix.length + selected.length;

    _controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: cursorOffset),
    );
    _focusNode.requestFocus();
  }

  void _handleSubmit() {
    final composing = _controller.value.composing;
    if (composing.isValid && !composing.isCollapsed) return;
    final text = _controller.text.trim();
    if (text.isEmpty) return;
    if (widget.isGenerating || _isSubmitting) return;
    unawaited(_submitText(text, clearInputIfMatch: true));
  }

  Future<void> _submitText(
    String text, {
    required bool clearInputIfMatch,
  }) async {
    if (_isSubmitting || widget.isGenerating) return;
    final keyAtSubmit = _loadedDraftKey;
    final rawInputSnapshot = clearInputIfMatch ? _controller.text : '';
    final clearedOptimistically =
        clearInputIfMatch && rawInputSnapshot.trim() == text;

    if (clearedOptimistically) {
      // 发送瞬间立即清空输入框与会话草稿（含清空 IME composing 态），
      // 避免网络往返或进入静谧赏画生成态期间已发送文本滞留在输入框中。
      _draftRevision++;
      _draftChanged = false;
      _controller.removeListener(_onDraftChanged);
      _controller.value = TextEditingValue.empty;
      _controller.addListener(_onDraftChanged);
      if (_activeSlashQuery != null) {
        _activeSlashQuery = null;
        _slashDismissed = false;
      }
      widget.onDraftChanged?.call('');
      if (keyAtSubmit != null && keyAtSubmit.isNotEmpty) {
        unawaited(ChatDraftStore.instance.remove(keyAtSubmit));
      }
    }

    setState(() => _isSubmitting = true);
    var accepted = true;
    try {
      final result = await widget.onSend(text);
      if (result == false) {
        accepted = false;
      }
    } catch (_) {
      accepted = false;
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }

    if (!accepted) {
      // P0-3 防丢稿回滚：若发送失败或被拦截，只要用户尚未键入新内容，立即完整恢复原文与持久化草稿
      final restoreText =
          rawInputSnapshot.isNotEmpty ? rawInputSnapshot : text;
      if (clearedOptimistically) {
        if (mounted && _controller.text.isEmpty) {
          _controller.removeListener(_onDraftChanged);
          _controller.value = TextEditingValue(
            text: restoreText,
            selection: TextSelection.collapsed(offset: restoreText.length),
          );
          _controller.addListener(_onDraftChanged);
          _draftChanged = true;
          widget.onDraftChanged?.call(restoreText);
        }
        if (keyAtSubmit != null && keyAtSubmit.isNotEmpty) {
          final currentDraft = await ChatDraftStore.instance.read(keyAtSubmit);
          if (currentDraft.isEmpty) {
            ChatDraftStore.instance.flushImmediately(keyAtSubmit, restoreText);
          }
        }
      } else if (keyAtSubmit != null &&
          keyAtSubmit.isNotEmpty &&
          clearInputIfMatch) {
        ChatDraftStore.instance.flushImmediately(
          keyAtSubmit,
          _controller.text.isNotEmpty ? _controller.text : restoreText,
        );
      }
      return;
    }

    if (clearInputIfMatch) {
      if (mounted && _controller.text.trim() == text) {
        _controller.removeListener(_onDraftChanged);
        _controller.value = TextEditingValue.empty;
        _controller.addListener(_onDraftChanged);
        _draftChanged = false;
        widget.onDraftChanged?.call('');
      }
      if (keyAtSubmit != null && keyAtSubmit.isNotEmpty) {
        final currentDraft = await ChatDraftStore.instance.read(keyAtSubmit);
        if (currentDraft.trim() == text) {
          await ChatDraftStore.instance.remove(keyAtSubmit);
        }
      }
    } else if (mounted && _controller.text.trim() == text) {
      _controller.removeListener(_onDraftChanged);
      _controller.value = TextEditingValue.empty;
      _controller.addListener(_onDraftChanged);
      _draftChanged = false;
      if (keyAtSubmit != null && keyAtSubmit.isNotEmpty) {
        unawaited(ChatDraftStore.instance.remove(keyAtSubmit));
      }
    }
  }

  void _cancelRecording() {
    _recordingEpoch++;
    _recordTimer?.cancel();
    _recordTimer = null;
    _startingRecording = false;
    _isRecording = false;
    _cancelOnRelease = false;
    final pending = _recorderIdle;
    final cancel = VoiceService.instance.cancelRecording();
    _recorderIdle = Future.wait([pending, cancel]).then((_) {});
  }

  void _beginRecording() {
    if (_startingRecording || _isRecording || widget.isGenerating) return;
    _startingRecording = true;
    final epoch = ++_recordingEpoch;
    HapticFeedback.mediumImpact();
    _recorderIdle = _recorderIdle.then((_) => _startRecording(epoch));
  }

  Future<void> _startRecording(int epoch) async {
    if (!mounted || epoch != _recordingEpoch) return;
    final ok = await VoiceService.instance.startRecording();
    if (!mounted || epoch != _recordingEpoch || widget.isGenerating) {
      if (mounted && epoch == _recordingEpoch) _startingRecording = false;
      await VoiceService.instance.cancelRecording();
      return;
    }
    _startingRecording = false;
    if (!ok) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('请先授予麦克风录音权限后再试')),
        );
      }
      return;
    }

    setState(() {
      _isRecording = true;
      _cancelOnRelease = false;
      _recordSeconds = 0;
    });

    _recordTimer?.cancel();
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted || epoch != _recordingEpoch) return;
      setState(() => _recordSeconds++);
      if (_recordSeconds >= 60) {
        _finishRecording(cancelled: false);
      }
    });
  }

  Future<void> _finishRecording({required bool cancelled}) async {
    if (_startingRecording) {
      _cancelRecording();
      return;
    }
    if (!_isRecording) return;
    final epoch = ++_recordingEpoch;
    _recordTimer?.cancel();
    _recordTimer = null;

    final elapsed = _recordSeconds < 1 ? 1 : _recordSeconds;
    setState(() {
      _isRecording = false;
      _cancelOnRelease = false;
    });

    if (cancelled) {
      _cancelRecording();
      return;
    }

    HapticFeedback.lightImpact();
    final stop = VoiceService.instance.stopRecording();
    _recorderIdle = stop.then((_) {});
    final path = await stop;
    if (!mounted || epoch != _recordingEpoch || widget.isGenerating) return;
    widget.onSendVoice(elapsed, path);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final metrics = TavernAdaptiveMetrics.of(context);
    final isPointerDesktop = !metrics.isTouchPrimary;
    final compactChrome = metrics.shouldCollapseSecondaryChrome;
    final actionExtent = metrics.inputActionExtent;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          12,
          compactChrome ? 4 : 6,
          12,
          compactChrome ? 6 : 10,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.costEstimateListenable != null)
              ValueListenableBuilder<ChatCostEstimate?>(
                valueListenable: widget.costEstimateListenable!,
                builder: (context, est, _) {
                  if (est == null) return const SizedBox.shrink();
                  return _CostEstimatePill(
                    estimate: est,
                    accentColor: widget.accentColor,
                  );
                },
              ),
            // 录音中实时声波状态横条
            if (_isRecording)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: GlassSurface(
                  blur: widget.blur + 4,
                  color: _cancelOnRelease
                      ? Colors.redAccent.withOpacityCompat(0.88)
                      : tokens.surfaceElevated,
                  borderRadius: BorderRadius.circular(18),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _cancelOnRelease
                            ? Icons.delete_forever_rounded
                            : Icons.graphic_eq_rounded,
                        color: _cancelOnRelease
                            ? Colors.white
                            : widget.accentColor,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          _cancelOnRelease
                              ? '松开手指，取消发送'
                              : '正在录音 00:${_recordSeconds.toString().padLeft(2, '0')} · 上滑取消',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _cancelOnRelease
                                ? Colors.white
                                : tokens.primaryText,
                          ),
                        ),
                      ),
                      TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(0, 32),
                        ),
                        onPressed: () => _finishRecording(cancelled: true),
                        child: Text(
                          '取消',
                          style: TextStyle(
                            fontSize: 12.2,
                            color: _cancelOnRelease
                                ? Colors.white
                                : Colors.redAccent,
                          ),
                        ),
                      ),
                      FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: widget.accentColor,
                          foregroundColor: Colors.white,
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          minimumSize: const Size(0, 32),
                        ),
                        onPressed: () => _finishRecording(cancelled: false),
                        child: const Text(
                          '发送语音',
                          style: TextStyle(fontSize: 12.2),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // 零遮挡斜杠指令速唤面板（仅在输入 / 开头时悬浮在输入栏正上方，按 Esc 或清掉 / 立即消失）
            if (_activeSlashQuery != null)
              Builder(
                builder: (context) {
                  final matches = _buildSlashCommands();
                  if (matches.isEmpty) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 7),
                    child: GlassSurface(
                      key: const Key('chat_slash_command_panel'),
                      blur: widget.blur + 6,
                      color: tokens.surfaceElevated.withOpacityCompat(0.95),
                      borderColor: widget.accentColor.withOpacityCompat(0.45),
                      borderRadius: BorderRadius.circular(18),
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 204),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Padding(
                              padding: const EdgeInsets.fromLTRB(12, 2, 8, 4),
                              child: Row(
                                children: [
                                  Text(
                                    '⚡ 酒馆快捷指令',
                                    style: TextStyle(
                                      fontSize: 11.2,
                                      fontWeight: FontWeight.w800,
                                      color: widget.accentColor,
                                    ),
                                  ),
                                  const Spacer(),
                                  Text(
                                    'Enter 执行 / Esc 关闭',
                                    style: TextStyle(
                                      fontSize: 10.6,
                                      color: tokens.secondaryText,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  GestureDetector(
                                    key: const Key('chat_slash_close_btn'),
                                    onTap: () => setState(() {
                                      _slashDismissed = true;
                                      _activeSlashQuery = null;
                                    }),
                                    child: Padding(
                                      padding: const EdgeInsets.all(2),
                                      child: Icon(
                                        Icons.close_rounded,
                                        size: 14,
                                        color: tokens.secondaryText,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Flexible(
                              child: ListView.builder(
                                shrinkWrap: true,
                                padding: EdgeInsets.zero,
                                itemCount: matches.length,
                                itemBuilder: (ctx, idx) {
                                  final item = matches[idx];
                                  return Material(
                                    type: MaterialType.transparency,
                                    child: InkWell(
                                      key: Key(
                                        'slash_cmd_${item.cmd.substring(1)}',
                                      ),
                                      onTap: () => _executeSlashCommand(item),
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 6.5,
                                        ),
                                        child: Row(
                                          children: [
                                            Text(
                                              item.emoji,
                                              style:
                                                  const TextStyle(fontSize: 15),
                                            ),
                                            const SizedBox(width: 8),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 6.5,
                                                vertical: 1.5,
                                              ),
                                              decoration: BoxDecoration(
                                                color: widget.accentColor
                                                    .withOpacityCompat(0.16),
                                                borderRadius:
                                                    BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                item.cmd,
                                                style: TextStyle(
                                                  fontSize: 11.6,
                                                  fontWeight: FontWeight.w800,
                                                  color: widget.accentColor,
                                                ),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Text(
                                                    item.title,
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                    style: TextStyle(
                                                      fontSize: 12.2,
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      color: tokens.primaryText,
                                                    ),
                                                  ),
                                                  Text(
                                                    item.subtitle,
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
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),

            // 快捷符号栏（仅键盘模式且非矮屏软键盘拥挤态自动展示，紧凑态点右侧星杖仍可手动展开，右侧柔和渐隐提示横向滑动）
            if (!_isVoiceMode)
              AnimatedCrossFade(
                duration: const Duration(milliseconds: 180),
                crossFadeState: (_showQuickSymbols &&
                        (!compactChrome || _forceQuickSymbolsInCompact))
                    ? CrossFadeState.showFirst
                    : CrossFadeState.showSecond,
                firstChild: Padding(
                  padding: const EdgeInsets.only(bottom: 7),
                  child: Row(
                    children: [
                      Expanded(
                        child: ShaderMask(
                          shaderCallback: (bounds) => const LinearGradient(
                            begin: Alignment.centerLeft,
                            end: Alignment.centerRight,
                            stops: [0.0, 0.92, 1.0],
                            colors: [
                              Colors.white,
                              Colors.white,
                              Colors.transparent,
                            ],
                          ).createShader(bounds),
                          blendMode: BlendMode.dstIn,
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            physics: const BouncingScrollPhysics(),
                            padding: const EdgeInsets.only(right: 16),
                            child: Row(
                              children: [
                              _QuickSymbolChip(
                                label: '*动作*',
                                onTap: () => _insertWrapper('*', '*'),
                              ),
                              const SizedBox(width: 7),
                              _QuickSymbolChip(
                                label: '「对话」',
                                onTap: () => _insertWrapper('「', '」'),
                              ),
                              const SizedBox(width: 7),
                              _QuickSymbolChip(
                                label: '((OOC))',
                                onTap: () => _insertWrapper('((', '))'),
                              ),
                              if (widget.onDirectorWhisperChanged != null) ...[
                                const SizedBox(width: 7),
                                _QuickSymbolChip(
                                  key: const Key('chat_quick_whisper_chip'),
                                  label: widget.directorWhisper.trim().isNotEmpty
                                      ? '🤫 纸条✓'
                                      : '🤫 纸条',
                                  highlighted:
                                      widget.directorWhisper.trim().isNotEmpty ||
                                          _showWhisperStrip,
                                  accentColor: widget.accentColor,
                                  onTap: () => setState(
                                    () => _showWhisperStrip = !_showWhisperStrip,
                                  ),
                                ),
                              ],
                              if (widget.characterId != null &&
                                  widget.characterId!.isNotEmpty) ...[
                                const SizedBox(width: 7),
                                _QuickSymbolChip(
                                  key: const Key('chat_quick_plot_spark_chip'),
                                  label: '⚡ 破冰',
                                  onTap: _openPlotSparkSheet,
                                ),
                              ],
                              if (widget.onOpenClicheRadar != null) ...[
                                const SizedBox(width: 7),
                                _QuickSymbolChip(
                                  key: const Key('chat_quick_cliche_chip'),
                                  label: widget.bannedPhraseCount > 0
                                      ? '🧹 避雷(${widget.bannedPhraseCount})'
                                      : (widget.clicheWarningCount > 0
                                          ? '🧹 套话(${widget.clicheWarningCount})'
                                          : '🧹 避雷'),
                                  highlighted: widget.bannedPhraseCount > 0 ||
                                      widget.clicheWarningCount > 0,
                                  accentColor: widget.clicheWarningCount > 0 &&
                                          widget.bannedPhraseCount == 0
                                      ? const Color(0xFFF59E0B)
                                      : widget.accentColor,
                                  onTap: widget.onOpenClicheRadar!,
                                ),
                              ],
                              if (widget.onOpenAmbientStage != null) ...[
                                const SizedBox(width: 7),
                                _QuickSymbolChip(
                                  key: const Key('chat_quick_ambient_chip'),
                                  label: (widget.ambientBadgeText ?? '')
                                          .trim()
                                          .isNotEmpty
                                      ? widget.ambientBadgeText!
                                      : '🎧 氛围',
                                  highlighted: (widget.ambientBadgeText ?? '')
                                      .trim()
                                      .isNotEmpty,
                                  accentColor: widget.accentColor,
                                  onTap: widget.onOpenAmbientStage!,
                                ),
                              ],
                              if (widget.onFetchSuggestions != null) ...[
                                const SizedBox(width: 7),
                                _QuickSymbolChip(
                                  label: '✨ 灵感',
                                  onTap: _openSuggestions,
                                ),
                              ],
                              const SizedBox(width: 7),
                              _QuickSymbolChip(
                                key: const Key('chat_quick_trpg_dice_chip'),
                                label: '🎲 骰子',
                                onTap: _openTrpgDiceSheet,
                              ),
                              const SizedBox(width: 7),
                              _QuickSymbolChip(
                                key: const Key('chat_quick_trpg_event_chip'),
                                label: '🃏 事件卡',
                                onTap: _openTrpgEventSheet,
                              ),
                              if (TavernApiClient.instance.hasToken)
                                IconButton(
                                  icon: const Icon(
                                    Icons.bookmarks_outlined,
                                    size: 18,
                                  ),
                                  tooltip: '快捷回复',
                                  onPressed: _quickReplies,
                                  visualDensity: VisualDensity.compact,
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Tooltip(
                        message: '收起 RP 快捷符号栏',
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: GestureDetector(
                            key: const Key('chat_collapse_quick_symbols_btn'),
                            behavior: HitTestBehavior.opaque,
                            onTap: () => _setShowQuickSymbols(
                              false,
                              forceInCompact: false,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.all(4),
                              child: Icon(
                                Icons.keyboard_arrow_down_rounded,
                                size: 18,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                secondChild: const SizedBox.shrink(),
              ),

            // 导演秘密纸条折叠条（仅对本轮生效，发送后自动消散，绝不污染聊天正文）
            if (!_isVoiceMode &&
                widget.onDirectorWhisperChanged != null &&
                (_showWhisperStrip || widget.directorWhisper.trim().isNotEmpty))
              Padding(
                padding: const EdgeInsets.only(bottom: 7),
                child: Container(
                  key: const Key('director_whisper_strip'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: widget.accentColor.withOpacityCompat(
                      tokens.isDark ? 0.16 : 0.10,
                    ),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: widget.accentColor.withOpacityCompat(0.42),
                    ),
                  ),
                  child: Row(
                    children: [
                      Text(
                        '🤫 秘密纸条',
                        style: TextStyle(
                          fontSize: 11.8,
                          fontWeight: FontWeight.w800,
                          color: widget.accentColor,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          key: const Key('director_whisper_input'),
                          controller: _whisperController,
                          maxLines: 1,
                          onChanged: (v) => widget.onDirectorWhisperChanged!(v),
                          style: TextStyle(
                            fontSize: 12.6,
                            color: tokens.primaryText,
                          ),
                          decoration: InputDecoration(
                            isDense: true,
                            border: InputBorder.none,
                            hintText: '悄悄交代导演下一轮怎么演（发送后自动消散，不入正文）…',
                            hintStyle: TextStyle(
                              fontSize: 12,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: '清空并收起纸条',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 26,
                          height: 26,
                        ),
                        onPressed: () {
                          _whisperController.clear();
                          widget.onDirectorWhisperChanged!('');
                          setState(() => _showWhisperStrip = false);
                        },
                        icon: Icon(
                          Icons.close_rounded,
                          size: 16,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            // 主悬浮胶囊栏（语音按钮、输入框、发送按钮严格水平居中对齐，触控平板 44x44 舒适热区）
            GlassSurface(
              blur: widget.blur,
              color: tokens.surfaceElevated,
              borderRadius: BorderRadius.circular(28),
              padding: EdgeInsets.fromLTRB(
                10,
                compactChrome ? 5 : (isPointerDesktop ? 7 : 6),
                10,
                compactChrome ? 5 : (isPointerDesktop ? 7 : 6),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  // 左侧：语音 / 键盘模式切换按钮（触控平板 44x44 / 桌面 42x42 / 手机 40x40 与右侧发送按钮等高居中）
                  Semantics(
                    button: true,
                    label: _isVoiceMode ? '切换键盘输入' : '切换语音发送',
                    child: SizedBox(
                      width: actionExtent,
                      height: actionExtent,
                      child: IconButton(
                        key: const Key('toggle_voice_input_mode'),
                        padding: EdgeInsets.zero,
                        constraints: BoxConstraints.tightFor(
                          width: actionExtent,
                          height: actionExtent,
                        ),
                        icon: Icon(
                          _isVoiceMode
                              ? Icons.keyboard_alt_outlined
                              : Icons.mic_none_rounded,
                          size: 21,
                          color: _isVoiceMode
                              ? widget.accentColor
                              : tokens.primaryText,
                        ),
                        tooltip: _isVoiceMode ? '切换键盘输入' : '切换语音发送',
                        onPressed: () {
                          FocusScope.of(context).unfocus();
                          setState(() => _isVoiceMode = !_isVoiceMode);
                        },
                      ),
                    ),
                  ),

                  const SizedBox(width: 6),

                  // 中间：按住说话胶囊 或 文本输入框
                  Expanded(
                    child: _isVoiceMode
                        ? MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: GestureDetector(
                              key: const Key('hold_to_talk_button'),
                            onTap: () {
                              if (_isRecording) {
                                _finishRecording(cancelled: false);
                              } else {
                                _beginRecording();
                              }
                            },
                            onLongPressStart: (_) => _beginRecording(),
                            onLongPressMoveUpdate: (details) {
                              final shouldCancel =
                                  details.localOffsetFromOrigin.dy < -45;
                              if (shouldCancel != _cancelOnRelease) {
                                setState(
                                  () => _cancelOnRelease = shouldCancel,
                                );
                              }
                            },
                            onLongPressEnd: (_) => _finishRecording(
                              cancelled: _cancelOnRelease,
                            ),
                            child: Container(
                              height: 38,
                              decoration: BoxDecoration(
                                color: _isRecording
                                    ? widget.accentColor.withOpacityCompat(0.24)
                                    : tokens.primaryText
                                        .withOpacityCompat(0.07),
                                borderRadius: BorderRadius.circular(20),
                                border: Border.all(
                                  color: _isRecording
                                      ? widget.accentColor
                                      : tokens.glassBorder,
                                ),
                              ),
                              alignment: Alignment.center,
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(
                                    _isRecording
                                        ? Icons.graphic_eq_rounded
                                        : Icons.mic_rounded,
                                    size: 18,
                                    color: _isRecording
                                        ? widget.accentColor
                                        : tokens.primaryText,
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    _isRecording
                                        ? '松开 立即发送语音'
                                        : '按住说话 / 点击录音',
                                    style: TextStyle(
                                      fontSize: 14,
                                      fontWeight: FontWeight.w600,
                                      color: _isRecording
                                          ? widget.accentColor
                                          : tokens.primaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            ),
                          )
                        : TextField(
                            controller: _controller,
                            focusNode: _focusNode,
                            minLines: 1,
                            maxLines: 5,
                            textAlignVertical: TextAlignVertical.center,
                            textInputAction: TextInputAction.newline,
                            style: TextStyle(
                              fontSize: 15,
                              color: tokens.primaryText,
                              height: 1.35,
                            ),
                            decoration: InputDecoration(
                              hintText: isPointerDesktop
                                  ? '输入动作或对话，键入 / 呼出指令（Enter 发送，Shift+Enter 换行）…'
                                  : (metrics.isTouchTablet
                                      ? '输入动作或对话，键入 / 呼出指令（外接键盘 ${metrics.isApplePlatform ? '⌘' : 'Ctrl'}+Enter 发送）…'
                                      : '输入动作或对话，或键入 / 呼出指令…'),
                              hintStyle: TextStyle(
                                color: tokens.secondaryText
                                    .withOpacityCompat(0.72),
                                fontSize: 14,
                              ),
                              border: InputBorder.none,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 8,
                                horizontal: 2,
                              ),
                            ),
                          ),
                  ),

                  const SizedBox(width: 8),

                  // 快捷符号展开按钮（键盘模式下）
                  if (!_isVoiceMode &&
                      (!_showQuickSymbols ||
                          (compactChrome && !_forceQuickSymbolsInCompact))) ...[
                    SizedBox(
                      width: metrics.isTouchTablet ? 40 : 34,
                      height: actionExtent,
                      child: IconButton(
                        padding: EdgeInsets.zero,
                        constraints: BoxConstraints.tightFor(
                          width: metrics.isTouchTablet ? 40 : 34,
                          height: actionExtent,
                        ),
                        tooltip: '展开 RP 快捷符号与灵感',
                        icon: Icon(
                          Icons.auto_fix_high_rounded,
                          size: 19,
                          color: tokens.secondaryText,
                        ),
                        onPressed: () => _setShowQuickSymbols(
                          true,
                          forceInCompact: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                  ],

                  // 发送 / 停止按钮（生成中自带发送防连点宽限期 + 二次轻点确认，彻底避免阅读流式正文时误触打断）
                  if (!_isVoiceMode || widget.isGenerating)
                    Semantics(
                      button: true,
                      label: widget.isGenerating
                          ? (_confirmStopArmed ? '再次点击确认停止生成' : '准备停止生成')
                          : '发送消息',
                      child: Tooltip(
                        message: widget.isGenerating
                            ? (_confirmStopArmed
                                ? '再次点击立即停止本次生成'
                                : '点击准备停止（需二次确认防误触）')
                            : (isPointerDesktop
                                ? '发送消息 (Enter)'
                                : '发送消息'),
                        child: MouseRegion(
                          cursor: SystemMouseCursors.click,
                          child: TavernPressScale(
                            pressedScale: 0.94,
                            child: GestureDetector(
                              key: const Key('chat_send_or_stop_btn'),
                              onTap: widget.isGenerating
                                  ? _handleStopTap
                                  : _handleSubmit,
                              child: AnimatedContainer(
                                duration: const Duration(milliseconds: 180),
                                curve: Curves.easeOutCubic,
                                constraints: BoxConstraints(
                                  minWidth: actionExtent,
                                  minHeight: actionExtent,
                                ),
                                height: actionExtent,
                                padding: (widget.isGenerating && _confirmStopArmed)
                                    ? const EdgeInsets.symmetric(horizontal: 11)
                                    : EdgeInsets.zero,
                                decoration: BoxDecoration(
                                  borderRadius:
                                      BorderRadius.circular(actionExtent / 2),
                                  color: widget.isGenerating
                                      ? (_confirmStopArmed
                                          ? const Color(0xFFDC2626)
                                          : Colors.redAccent
                                              .withOpacityCompat(0.78))
                                      : widget.accentColor,
                                  border: (widget.isGenerating && _confirmStopArmed)
                                      ? Border.all(
                                          color: Colors.white
                                              .withOpacityCompat(0.75),
                                          width: 1.4,
                                        )
                                      : null,
                                  boxShadow: [
                                    BoxShadow(
                                      color: (widget.isGenerating
                                              ? Colors.redAccent
                                              : widget.accentColor)
                                          .withOpacityCompat(0.32),
                                      blurRadius: 10,
                                      offset: const Offset(0, 3),
                                    ),
                                  ],
                                ),
                                alignment: Alignment.center,
                                child: (widget.isGenerating && _confirmStopArmed)
                                    ? const Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Icon(
                                            Icons.stop_rounded,
                                            color: Colors.white,
                                            size: 16,
                                          ),
                                          SizedBox(width: 3),
                                          Text(
                                            '确认停止',
                                            style: TextStyle(
                                              color: Colors.white,
                                              fontSize: 11.8,
                                              fontWeight: FontWeight.w800,
                                              height: 1.0,
                                            ),
                                          ),
                                        ],
                                      )
                                    : Icon(
                                        widget.isGenerating
                                            ? Icons.stop_rounded
                                            : Icons.arrow_upward_rounded,
                                        color: Colors.white,
                                        size: 20,
                                      ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SlashCommandEntry {
  const _SlashCommandEntry({
    required this.cmd,
    required this.emoji,
    required this.title,
    required this.subtitle,
    required this.onExecute,
  });

  final String cmd;
  final String emoji;
  final String title;
  final String subtitle;
  final VoidCallback onExecute;
}

class _QuickSymbolChip extends StatelessWidget {
  const _QuickSymbolChip({
    super.key,
    required this.label,
    required this.onTap,
    this.highlighted = false,
    this.accentColor,
  });

  final String label;
  final VoidCallback onTap;
  final bool highlighted;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isDesktop = MediaQuery.sizeOf(context).width >= 960;
    final tint = accentColor ?? tokens.accent;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: TavernPressScale(
        pressedScale: 0.94,
        child: GestureDetector(
          onTap: onTap,
          child: GlassSurface(
            blur: 10,
            color: highlighted
                ? tint.withOpacityCompat(tokens.isDark ? 0.24 : 0.16)
                : null,
            borderColor: highlighted ? tint.withOpacityCompat(0.55) : null,
            borderRadius: BorderRadius.circular(999),
            padding: EdgeInsets.symmetric(
              horizontal: isDesktop ? 12 : 11,
              vertical: isDesktop ? 5.5 : 5,
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: isDesktop ? 12.6 : 12.0,
                fontWeight: highlighted ? FontWeight.w700 : FontWeight.w500,
                color: highlighted
                    ? tint
                    : tokens.primaryText.withOpacityCompat(0.92),
              ),
            ),
          ),
        ),
      ),
    );
  }
}


class _CostEstimatePill extends StatelessWidget {
  const _CostEstimatePill({
    required this.estimate,
    required this.accentColor,
  });

  final ChatCostEstimate estimate;
  final Color accentColor;

  String _fmtTok(int n) {
    if (n >= 1000) return '${(n / 1000).toStringAsFixed(1)}k';
    return '$n';
  }

  String _fmtCost(double v) {
    if (v <= 0) return '0';
    if (v < 0.001) return v.toStringAsFixed(5);
    return v.toStringAsFixed(3);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final isWarn = estimate.isMetered && !estimate.canAfford;
    final tint = isWarn
        ? Colors.redAccent
        : (estimate.isMetered ? accentColor : tokens.secondaryText);
    final text = estimate.isMetered
        ? (isWarn
            ? '余额不足 · 预计需 ¥${_fmtCost(estimate.reserveAmount)}（约 ${_fmtTok(estimate.estimatedInputTokens)} tok）'
            : '约 ${_fmtTok(estimate.estimatedInputTokens)} tok · 预计 ¥${_fmtCost(estimate.minCost)}~${_fmtCost(estimate.maxCost)}')
        : '${estimate.label} · 约 ${_fmtTok(estimate.estimatedInputTokens)} tok';

    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Align(
        alignment: Alignment.centerRight,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            key: const Key('chat_cost_estimate_pill'),
            borderRadius: BorderRadius.circular(999),
            onTap: () {
              showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  backgroundColor: tokens.surfaceElevated,
                  title: Text(
                    estimate.isMetered ? '请求前 Token 与费用预估' : '当前通道说明',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                  content: Text(
                    estimate.isMetered
                        ? '模型：${estimate.modelDisplayName}\n'
                            '预计输入：~${estimate.estimatedInputTokens} tokens\n'
                            '最大输出上限：${estimate.estimatedMaxOutputTokens} tokens\n'
                            '最低预估：¥${_fmtCost(estimate.minCost)}（命中缓存）\n'
                            '最高预留：¥${_fmtCost(estimate.reserveAmount)}\n'
                            '当前钱包余额：¥${estimate.walletBalance.toStringAsFixed(4)}'
                        : '当前使用 ${estimate.label}（${estimate.modelDisplayName}），不扣除平台钱包余额。\n'
                            '预计输入：~${estimate.estimatedInputTokens} tokens',
                    style: TextStyle(
                      fontSize: 13,
                      color: tokens.secondaryText,
                      height: 1.5,
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('知道了'),
                    ),
                  ],
                ),
              );
            },
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(
                color: tint.withOpacityCompat(tokens.isDark ? 0.14 : 0.08),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: tint.withOpacityCompat(0.28),
                  width: 0.75,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    isWarn
                        ? Icons.warning_amber_rounded
                        : (estimate.isMetered
                            ? Icons.payments_outlined
                            : Icons.bolt_rounded),
                    size: 12,
                    color: tint,
                  ),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      text,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: tint,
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
}
