import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/audio/character_tts_service.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/local_subscription_service.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../chat/presentation/widgets/tts_voice_library_picker.dart';
import '../../image_gen/presentation/image_gen_controller.dart';
import '../../image_gen/presentation/image_gen_studio_widgets.dart';
import 'local_subscription_dialog.dart';

/// 模型与语音接口中心（独立抽屉页面）
/// - 将「云端对话大模型密钥接口」与「角色情感配音大模型接口」统一收纳为专属工作台
/// - 双方均支持输入 Base URL + API Key 查询模型列表，按需多选勾选 1 / 2 / 3 或更多喜欢的模型批量保存
/// - 每条已保存模型独立成卡展示：默认启用，支持单独启用/关闭开关、一键设为当前使用以及删除
class ModelHubScreen extends ConsumerStatefulWidget {
  const ModelHubScreen({
    super.key,
    this.initialTab = 0,
  });

  /// 0 = 云端对话大模型接口，1 = 角色配音大模型接口，2 = 剧情生图与写词工坊
  final int initialTab;

  @override
  ConsumerState<ModelHubScreen> createState() => _ModelHubScreenState();
}

class _ModelHubScreenState extends ConsumerState<ModelHubScreen> {
  static const List<({String label, String url})> _llmChannelPresets = [
    (label: 'DeepSeek', url: 'https://api.deepseek.com/v1'),
    (label: 'OpenAI', url: 'https://api.openai.com/v1'),
    (
      label: 'Gemini 兼容',
      url: 'https://generativelanguage.googleapis.com/v1beta/openai',
    ),
    (label: '硅基流动', url: 'https://api.siliconflow.cn/v1'),
    (label: 'OpenRouter', url: 'https://openrouter.ai/api/v1'),
  ];

  static const Map<String, String> _ttsDefaultBaseUrls = {
    'openai': 'https://api.openai.com/v1',
    'gemini': 'https://generativelanguage.googleapis.com',
    'fish': 'https://api.fish.audio',
  };

  late int _activeTab;

  // ── 对话大模型接口表单与多选状态 ──
  late final TextEditingController _llmBaseUrlCtrl;
  late final TextEditingController _llmApiKeyCtrl;
  final TextEditingController _llmSearchCtrl = TextEditingController();
  final TextEditingController _llmManualModelCtrl = TextEditingController();
  bool _llmObscureKey = true;
  bool _llmQuerying = false;
  bool _llmSaving = false;
  String? _llmQueryNotice;
  List<LlmModelOption> _llmCandidateModels = [];
  final Set<String> _llmSelectedIds = {};
  int _llmQuerySeq = 0;
  String? _llmQueriedBaseUrl;

  // ── 配音大模型接口表单与多选状态 ──
  String _ttsProvider = 'openai';
  late final TextEditingController _ttsBaseUrlCtrl;
  late final TextEditingController _ttsApiKeyCtrl;
  late final TextEditingController _ttsDefaultVoiceCtrl;
  final TextEditingController _ttsSearchCtrl = TextEditingController();
  final TextEditingController _ttsManualModelCtrl = TextEditingController();
  bool _ttsObscureKey = true;
  bool _ttsFallbackToEdge = true;
  bool _ttsQuerying = false;
  bool _ttsSaving = false;
  String? _ttsQueryNotice;
  List<TtsModelQueryOption> _ttsCandidateModels = [];
  final Set<String> _ttsSelectedIds = {};
  int _ttsQuerySeq = 0;
  String? _ttsQueriedBaseUrl;
  List<Map<String, dynamic>> _officialGlobalLlmModels = [];

  @override
  void initState() {
    super.initState();
    _activeTab = widget.initialTab.clamp(0, 2);

    final user = ref.read(authControllerProvider).user;
    final voice = ref.read(characterVoiceProvider);

    _llmBaseUrlCtrl = TextEditingController(
      text: user?.customLlmBaseUrl.isNotEmpty == true
          ? user!.customLlmBaseUrl
          : 'https://api.deepseek.com/v1',
    );
    _llmApiKeyCtrl = TextEditingController();

    final savedTtsProvider = voice.userTtsConfig.provider;
    _ttsProvider = (savedTtsProvider == 'gemini' ||
            savedTtsProvider == 'openai' ||
            savedTtsProvider == 'fish')
        ? savedTtsProvider
        : 'openai';
    _ttsBaseUrlCtrl = TextEditingController(
      text: voice.userTtsConfig.baseUrl.isNotEmpty
          ? voice.userTtsConfig.baseUrl
          : (_ttsDefaultBaseUrls[_ttsProvider] ?? 'https://api.openai.com/v1'),
    );
    _ttsApiKeyCtrl = TextEditingController();
    _ttsDefaultVoiceCtrl =
        TextEditingController(text: voice.userTtsConfig.defaultVoice);
    _ttsFallbackToEdge = voice.userTtsConfig.fallbackToEdge;
    _ttsCandidateModels =
        CharacterVoiceController.suggestedModelsForProvider(_ttsProvider);

    _llmBaseUrlCtrl.addListener(_onLlmBaseUrlChanged);
    _ttsBaseUrlCtrl.addListener(_onTtsBaseUrlChanged);

    Future.microtask(() async {
      if (!mounted) return;
      await ref.read(authControllerProvider.notifier).refreshProfile();
      if (!mounted) return;
      await ref.read(characterVoiceProvider.notifier).refreshEngineStatus();
      if (!mounted) return;
      await _loadOfficialGlobalLlmModels();
      if (!mounted) return;
      final refreshedUser = ref.read(authControllerProvider).user;
      final refreshedVoice = ref.read(characterVoiceProvider);
      if (refreshedUser != null &&
          refreshedUser.customLlmBaseUrl.isNotEmpty &&
          _llmBaseUrlCtrl.text.trim() == 'https://api.deepseek.com/v1') {
        _llmBaseUrlCtrl.text = refreshedUser.customLlmBaseUrl;
      }
      if (refreshedVoice.userTtsConfig.baseUrl.isNotEmpty &&
          _ttsApiKeyCtrl.text.isEmpty) {
        final p = refreshedVoice.userTtsConfig.provider;
        if (p == 'gemini' || p == 'openai' || p == 'fish') {
          setState(() {
            _ttsProvider = p;
            _ttsBaseUrlCtrl.text = refreshedVoice.userTtsConfig.baseUrl;
            _ttsDefaultVoiceCtrl.text =
                refreshedVoice.userTtsConfig.defaultVoice;
            _ttsFallbackToEdge = refreshedVoice.userTtsConfig.fallbackToEdge;
            if (_ttsCandidateModels.isEmpty) {
              _ttsCandidateModels =
                  CharacterVoiceController.suggestedModelsForProvider(p);
            }
          });
        }
      }
    });
  }

  Future<void> _loadOfficialGlobalLlmModels() async {
    if (!TavernApiClient.instance.hasToken) return;
    try {
      final res = await TavernApiClient.instance.getJson('/api/wallet/summary');
      if (!mounted) return;
      setState(() {
        _officialGlobalLlmModels = (res['officialModels'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .toList();
      });
    } catch (_) {}
  }

  Future<void> _activateGlobalDefaultLlm([String? modelName]) async {
    final err = await ref
        .read(authControllerProvider.notifier)
        .useGlobalDefaultLlm(modelName: modelName);
    if (!mounted) return;
    if (err != null) {
      _showToast(err);
      return;
    }
    if (localSubscriptionManager.state.isActive) {
      localSubscriptionManager.disconnect();
    }
    final globalModel = (modelName ?? '').trim().isNotEmpty
        ? modelName!.trim()
        : (ref.read(authControllerProvider).user?.globalDefaultLlm.model ??
            '全局兜底模型');
    _showToast('已切换为全局保存模型兜底：$globalModel（你的个人模型均已保留）');
  }

  Future<void> _activateOfficialGlobalLlm(
    String officialId,
    String displayName,
  ) async {
    final err = await ref.read(authControllerProvider.notifier).selectLlmChannel(
          channelMode: 'official',
          officialModelId: officialId,
        );
    if (!mounted) return;
    if (err != null) {
      _showToast(err);
      return;
    }
    if (localSubscriptionManager.state.isActive) {
      localSubscriptionManager.disconnect();
    }
    _showToast('已切换为全局官方模型：$displayName');
  }

  Future<void> _activateBuiltinTts(BuiltinTtsModelItem item) async {
    final err = await ref
        .read(characterVoiceProvider.notifier)
        .useBuiltinTtsModel(target: item.target);
    if (!mounted) return;
    if (err != null) {
      _showToast(err);
      return;
    }
    _showToast('已切换为${item.label}（你的个人配音模型均已保留）');
  }

  Future<void> _auditionBuiltinTts(BuiltinTtsModelItem item) async {
    if (!item.isActive) {
      final err = await ref
          .read(characterVoiceProvider.notifier)
          .useBuiltinTtsModel(target: item.target);
      if (!mounted) return;
      if (err != null) {
        _showToast(err);
        return;
      }
    }
    final err = await ref.read(characterVoiceProvider.notifier).auditionVoice(
          voiceConfig: const CharacterVoiceConfig(
            voicePresetId: 'sakura_genki',
          ),
          sampleText: '「不用担心 Key 失效哦，免费的微软神经语音随时都在这里陪你继续这段故事！」',
        );
    if (!mounted) return;
    if (err != null && err.isNotEmpty) {
      _showToast(err);
      return;
    }
    final notice = ref.read(characterVoiceProvider).lastNotice;
    if (notice.isNotEmpty) {
      _showToast(notice);
    }
  }

  void _onLlmBaseUrlChanged() {
    final current = _llmBaseUrlCtrl.text.trim();
    if (_llmQueriedBaseUrl != null && _llmQueriedBaseUrl != current) {
      _llmQuerySeq++;
      setState(() {
        _llmQueriedBaseUrl = null;
        _llmCandidateModels = [];
        _llmSelectedIds.clear();
        _llmQueryNotice = '接口地址已修改，请重新查询可用模型';
      });
    }
  }

  void _onTtsBaseUrlChanged() {
    final current = _ttsBaseUrlCtrl.text.trim();
    if (_ttsQueriedBaseUrl != null && _ttsQueriedBaseUrl != current) {
      _ttsQuerySeq++;
      setState(() {
        _ttsQueriedBaseUrl = null;
        _ttsCandidateModels =
            CharacterVoiceController.suggestedModelsForProvider(_ttsProvider);
        _ttsSelectedIds.clear();
        _ttsQueryNotice = '配音接口地址已修改，请重新查询可用模型';
      });
    }
  }

  @override
  void dispose() {
    _llmBaseUrlCtrl.removeListener(_onLlmBaseUrlChanged);
    _ttsBaseUrlCtrl.removeListener(_onTtsBaseUrlChanged);
    _llmBaseUrlCtrl.dispose();
    _llmApiKeyCtrl.dispose();
    _llmSearchCtrl.dispose();
    _llmManualModelCtrl.dispose();
    _ttsBaseUrlCtrl.dispose();
    _ttsApiKeyCtrl.dispose();
    _ttsDefaultVoiceCtrl.dispose();
    _ttsSearchCtrl.dispose();
    _ttsManualModelCtrl.dispose();
    super.dispose();
  }

  static int _guessLlmContextTokens(String modelId) {
    final m = modelId.toLowerCase();
    if (m.contains('1m') || m.contains('gemini') || m.contains('gpt-4.1')) {
      return 1048576;
    }
    if (m.contains('512k')) return 524288;
    if (m.contains('256k')) return 262144;
    if (m.contains('claude') || m.contains('200k') || m.contains('kimi')) {
      return 200000;
    }
    return 131072;
  }

  void _showToast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // 对话大模型交互逻辑
  // ═══════════════════════════════════════════════════════════

  Future<void> _queryLlmModels() async {
    if (_llmQuerying) return;
    final reqSeq = ++_llmQuerySeq;
    final reqBaseUrl = _llmBaseUrlCtrl.text.trim();
    final reqApiKey = _llmApiKeyCtrl.text.trim();
    setState(() {
      _llmQuerying = true;
      _llmQueryNotice = null;
    });
    final res = await ref
        .read(authControllerProvider.notifier)
        .fetchAvailableLlmModels(
          baseUrl: reqBaseUrl,
          apiKey: reqApiKey,
        );
    if (!mounted) return;
    if (reqSeq != _llmQuerySeq || _llmBaseUrlCtrl.text.trim() != reqBaseUrl) {
      setState(() => _llmQuerying = false);
      return;
    }
    setState(() {
      _llmQuerying = false;
      if (res.error != null) {
        _llmQueryNotice = res.error;
      } else {
        final effectiveUrl =
            (res.baseUrl != null && res.baseUrl!.isNotEmpty)
                ? res.baseUrl!.trim()
                : reqBaseUrl;
        _llmQueriedBaseUrl = effectiveUrl;
        if (effectiveUrl != _llmBaseUrlCtrl.text.trim()) {
          _llmBaseUrlCtrl.text = effectiveUrl;
        }
        _llmCandidateModels = res.models;
        _llmSelectedIds.clear();
        _llmQueryNotice = '已查询到 ${res.models.length} 个模型，请勾选想保存的模型（支持多选）';
      }
    });
  }

  void _addManualLlmCandidate() {
    final raw = _llmManualModelCtrl.text.trim();
    if (raw.isEmpty) {
      _showToast('请先输入想添加的对话模型名称（支持逗号或换行分隔多个）');
      return;
    }
    final parts = raw
        .split(RegExp(r'[,，\n\r]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (parts.isEmpty) return;

    setState(() {
      final existingIds = _llmCandidateModels.map((e) => e.id).toSet();
      for (final id in parts) {
        if (!existingIds.contains(id)) {
          _llmCandidateModels.insert(
            0,
            LlmModelOption(id: id, contextTokens: _guessLlmContextTokens(id)),
          );
          existingIds.add(id);
        }
        _llmSelectedIds.add(id);
      }
      _llmManualModelCtrl.clear();
      _llmQueryNotice = '已加入待选并自动勾选，点击下方按钮即可保存为独立启用模型';
    });
  }

  Future<void> _batchSaveSelectedLlmModels() async {
    if (_llmSaving) return;
    final selected = _llmCandidateModels
        .where((m) => _llmSelectedIds.contains(m.id))
        .toList();
    if (selected.isEmpty) {
      _showToast('请先勾选至少 1 个喜欢的对话模型');
      return;
    }
    setState(() => _llmSaving = true);
    final res = await ref
        .read(authControllerProvider.notifier)
        .batchSaveLlmModels(
          baseUrl: _llmBaseUrlCtrl.text.trim(),
          apiKey: _llmApiKeyCtrl.text.trim(),
          models: selected,
          activateFirst: true,
        );
    if (!mounted) return;
    setState(() => _llmSaving = false);
    if (res.error != null) {
      _showToast(res.error!);
      return;
    }
    if (localSubscriptionManager.state.isActive) {
      localSubscriptionManager.disconnect();
    }
    setState(() {
      _llmSelectedIds.clear();
    });
    final parts = <String>[];
    if (res.addedCount > 0) parts.add('新增 ${res.addedCount} 个');
    if (res.updatedCount > 0) parts.add('更新 ${res.updatedCount} 个');
    _showToast('已保存对话模型（${parts.isEmpty ? '已同步' : parts.join('，')}），默认全部启用');
  }

  Future<void> _toggleSavedLlmEnabled(
    SavedLlmModelItem item,
    bool enabled,
  ) async {
    final err = await ref
        .read(authControllerProvider.notifier)
        .updateSavedLlmModel(item.id, enabled: enabled);
    if (!mounted) return;
    if (err != null) {
      _showToast(err);
      return;
    }
    _showToast(enabled ? '已启用对话模型：${item.model}' : '已关闭对话模型：${item.model}');
  }

  Future<void> _activateSavedLlm(SavedLlmModelItem item) async {
    final err = await ref
        .read(authControllerProvider.notifier)
        .updateSavedLlmModel(item.id, activate: true);
    if (!mounted) return;
    if (err != null) {
      _showToast(err);
      return;
    }
    if (localSubscriptionManager.state.isActive) {
      localSubscriptionManager.disconnect();
    }
    _showToast('已切换当前对话模型为：${item.model}');
  }

  Future<void> _deleteSavedLlm(SavedLlmModelItem item) async {
    final err = await ref
        .read(authControllerProvider.notifier)
        .deleteSavedLlmModel(item.id);
    if (!mounted) return;
    if (err != null) {
      _showToast(err);
      return;
    }
    _showToast('已删除对话模型：${item.model}');
  }

  // ═══════════════════════════════════════════════════════════
  // 配音大模型交互逻辑
  // ═══════════════════════════════════════════════════════════

  void _switchTtsProvider(String nextProvider) {
    if (_ttsProvider == nextProvider) return;
    final oldDefault = _ttsDefaultBaseUrls[_ttsProvider] ?? '';
    _ttsQuerySeq++;
    _ttsQueriedBaseUrl = null;
    setState(() {
      _ttsProvider = nextProvider;
      if (_ttsBaseUrlCtrl.text.trim().isEmpty ||
          _ttsBaseUrlCtrl.text.trim() == oldDefault) {
        _ttsBaseUrlCtrl.text = _ttsDefaultBaseUrls[nextProvider] ?? '';
      }
      _ttsCandidateModels =
          CharacterVoiceController.suggestedModelsForProvider(nextProvider);
      _ttsSelectedIds.clear();
      _ttsQueryNotice = null;
    });
  }

  Future<void> _queryTtsModels() async {
    if (_ttsQuerying) return;
    final reqSeq = ++_ttsQuerySeq;
    final reqProvider = _ttsProvider;
    final reqBaseUrl = _ttsBaseUrlCtrl.text.trim();
    final reqApiKey = _ttsApiKeyCtrl.text.trim();
    setState(() {
      _ttsQuerying = true;
      _ttsQueryNotice = null;
    });
    final res = await ref
        .read(characterVoiceProvider.notifier)
        .queryUserTtsModels(
          provider: reqProvider,
          baseUrl: reqBaseUrl,
          apiKey: reqApiKey,
        );
    if (!mounted) return;
    if (reqSeq != _ttsQuerySeq ||
        _ttsProvider != reqProvider ||
        _ttsBaseUrlCtrl.text.trim() != reqBaseUrl) {
      setState(() => _ttsQuerying = false);
      return;
    }
    setState(() {
      _ttsQuerying = false;
      if (res.error != null) {
        _ttsQueryNotice = res.error;
      } else {
        final effectiveUrl =
            (res.baseUrl != null && res.baseUrl!.isNotEmpty)
                ? res.baseUrl!.trim()
                : reqBaseUrl;
        _ttsQueriedBaseUrl = effectiveUrl;
        if (effectiveUrl != _ttsBaseUrlCtrl.text.trim()) {
          _ttsBaseUrlCtrl.text = effectiveUrl;
        }
        _ttsCandidateModels = res.models;
        _ttsSelectedIds.clear();
        _ttsQueryNotice =
            res.notice ?? '已查询到 ${res.models.length} 个配音模型，请勾选想保存的模型';
      }
    });
  }

  void _addManualTtsCandidate() {
    final raw = _ttsManualModelCtrl.text.trim();
    if (raw.isEmpty) {
      _showToast('请先输入想添加的配音模型名称（如 tts-1-hd / gemini-3.8-flash-preview-tts）');
      return;
    }
    final parts = raw
        .split(RegExp(r'[,，\n\r]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (parts.isEmpty) return;

    setState(() {
      final existingIds = _ttsCandidateModels.map((e) => e.id).toSet();
      for (final id in parts) {
        if (!existingIds.contains(id)) {
          _ttsCandidateModels.insert(
            0,
            TtsModelQueryOption(
              id: id,
              label: id,
              recommended: true,
              defaultVoice: _ttsDefaultVoiceCtrl.text.trim(),
            ),
          );
          existingIds.add(id);
        }
        _ttsSelectedIds.add(id);
      }
      _ttsManualModelCtrl.clear();
      _ttsQueryNotice = '已加入待选并自动勾选，点击下方按钮即可保存为独立启用配音模型';
    });
  }

  Future<void> _batchSaveSelectedTtsModels() async {
    if (_ttsSaving) return;
    final selected = _ttsCandidateModels
        .where((m) => _ttsSelectedIds.contains(m.id))
        .toList();
    if (selected.isEmpty) {
      _showToast('请先勾选至少 1 个喜欢的配音模型');
      return;
    }
    setState(() => _ttsSaving = true);
    final res = await ref
        .read(characterVoiceProvider.notifier)
        .batchSaveUserTtsModels(
          provider: _ttsProvider,
          baseUrl: _ttsBaseUrlCtrl.text.trim(),
          apiKey: _ttsApiKeyCtrl.text.trim(),
          defaultVoice: _ttsDefaultVoiceCtrl.text.trim(),
          fallbackToEdge: _ttsFallbackToEdge,
          models: selected,
          activateFirst: true,
        );
    if (!mounted) return;
    setState(() => _ttsSaving = false);
    if (res.error != null) {
      _showToast(res.error!);
      return;
    }
    setState(() {
      _ttsSelectedIds.clear();
    });
    final parts = <String>[];
    if (res.addedCount > 0) parts.add('新增 ${res.addedCount} 个');
    if (res.updatedCount > 0) parts.add('更新 ${res.updatedCount} 个');
    _showToast('已保存配音模型（${parts.isEmpty ? '已同步' : parts.join('，')}），默认全部启用');
  }

  Future<void> _toggleSavedTtsEnabled(
    SavedTtsModelItem item,
    bool enabled,
  ) async {
    final err = await ref
        .read(characterVoiceProvider.notifier)
        .updateSavedTtsModel(item.id, enabled: enabled);
    if (!mounted) return;
    if (err != null) {
      _showToast(err);
      return;
    }
    _showToast(enabled ? '已启用配音模型：${item.model}' : '已关闭配音模型：${item.model}');
  }

  Future<void> _activateSavedTts(SavedTtsModelItem item) async {
    final err = await ref
        .read(characterVoiceProvider.notifier)
        .updateSavedTtsModel(item.id, activate: true);
    if (!mounted) return;
    if (err != null) {
      _showToast(err);
      return;
    }
    _showToast('已切换当前配音引擎为：${item.model}');
  }

  Future<void> _deleteSavedTts(SavedTtsModelItem item) async {
    final err = await ref
        .read(characterVoiceProvider.notifier)
        .deleteSavedTtsModel(item.id);
    if (!mounted) return;
    if (err != null) {
      _showToast(err);
      return;
    }
    _showToast('已删除配音模型：${item.model}');
  }

  String get _activeTtsConnectModelHint {
    if (_ttsSelectedIds.isNotEmpty) {
      return _ttsSelectedIds.first;
    }
    if (_ttsCandidateModels.isNotEmpty) {
      return _ttsCandidateModels.first.id;
    }
    return '';
  }

  Future<void> _openConnectVoiceLibrary() async {
    final picked = await showTtsVoiceLibrarySheet(
      context,
      ref,
      provider: _ttsProvider,
      model: _activeTtsConnectModelHint,
      baseUrl: _ttsBaseUrlCtrl.text.trim(),
      apiKey: _ttsApiKeyCtrl.text.trim(),
      initialVoiceId: _ttsDefaultVoiceCtrl.text.trim(),
      title: '从音源库快捷选取默认音色',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _ttsDefaultVoiceCtrl.text = picked;
    });
    _showToast(
      picked.isEmpty
          ? '已恢复按角色 10 套贴脸声线自动映射'
          : '已选取默认音色：$picked',
    );
  }

  Future<void> _pickVoiceForSavedTts(SavedTtsModelItem item) async {
    final picked = await showTtsVoiceLibrarySheet(
      context,
      ref,
      provider: item.provider,
      model: item.model,
      baseUrl: item.baseUrl,
      savedModelId: item.id,
      initialVoiceId: item.defaultVoice,
      title: '为「${item.model}」快捷选取默认音色',
    );
    if (picked == null || !mounted) return;
    final err = await ref
        .read(characterVoiceProvider.notifier)
        .updateSavedTtsModel(item.id, defaultVoice: picked);
    if (!mounted) return;
    if (err != null) {
      _showToast(err);
      return;
    }
    _showToast(
      picked.isEmpty
          ? '已清空「${item.model}」固定音色，恢复按角色自动映射'
          : '已将「${item.model}」默认音色设为：$picked',
    );
  }

  Future<void> _auditionSavedTts(SavedTtsModelItem item) async {
    if (!item.isActive || !item.enabled) {
      final err = await ref
          .read(characterVoiceProvider.notifier)
          .updateSavedTtsModel(item.id, activate: true);
      if (!mounted) return;
      if (err != null) {
        _showToast(err);
        return;
      }
    }
    final err = await ref.read(characterVoiceProvider.notifier).auditionVoice(
          voiceConfig: CharacterVoiceConfig(
            voicePresetId: 'sakura_genki',
            customVoiceId: item.defaultVoice,
          ),
          sampleText: '「欢迎光临墨屿酒馆，现在的声音正由你挑选的配音模型为你倾情演绎哦。」',
        );
    if (!mounted) return;
    if (err != null && err.isNotEmpty) {
      _showToast(err);
      return;
    }
    final notice = ref.read(characterVoiceProvider).lastNotice;
    if (notice.isNotEmpty) {
      _showToast(notice);
    }
  }

  // ═══════════════════════════════════════════════════════════
  // 公共视觉组件构建
  // ═══════════════════════════════════════════════════════════

  Widget _buildTabBar(
    TavernThemeTokens tokens, {
    required int llmEnabledCount,
    required int llmTotalCount,
    required int ttsEnabledCount,
    required int ttsTotalCount,
    required String imageGenBadge,
  }) {
    final compact = MediaQuery.sizeOf(context).width < 540;
    Widget buildTabButton({
      required Key key,
      required int index,
      required IconData icon,
      required String title,
      required String countLabel,
    }) {
      final selected = _activeTab == index;
      return Expanded(
        child: Material(
          color: selected
              ? tokens.accent.withOpacityCompat(tokens.isDark ? 0.24 : 0.16)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: key,
            onTap: () => setState(() => _activeTab = index),
            child: Container(
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 6 : 12,
                vertical: 10,
              ),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: selected
                      ? tokens.accent.withOpacityCompat(0.65)
                      : Colors.transparent,
                ),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    icon,
                    size: compact ? 15 : 17,
                    color: selected ? tokens.accent : tokens.secondaryText,
                  ),
                  SizedBox(width: compact ? 4 : 7),
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: compact ? 12.0 : 13.5,
                        fontWeight:
                            selected ? FontWeight.w800 : FontWeight.w600,
                        color: selected
                            ? tokens.primaryText
                            : tokens.secondaryText,
                      ),
                    ),
                  ),
                  if (!compact) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: selected
                            ? tokens.accent.withOpacityCompat(0.22)
                            : tokens.surfaceGlass.withOpacityCompat(0.75),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        countLabel,
                        style: TextStyle(
                          fontSize: 11.6,
                          fontWeight: FontWeight.w700,
                          color: selected ? tokens.accent : tokens.secondaryText,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated.withOpacityCompat(
          tokens.isDark ? 0.72 : 0.88,
        ),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Row(
        children: [
          buildTabButton(
            key: const Key('model_hub_tab_llm'),
            index: 0,
            icon: Icons.auto_awesome_rounded,
            title: compact ? '对话模型' : '云端对话大模型',
            countLabel: '$llmEnabledCount/$llmTotalCount',
          ),
          SizedBox(width: compact ? 4 : 6),
          buildTabButton(
            key: const Key('model_hub_tab_tts'),
            index: 1,
            icon: Icons.record_voice_over_rounded,
            title: compact ? '情感配音' : '角色配音大模型',
            countLabel: '$ttsEnabledCount/$ttsTotalCount',
          ),
          SizedBox(width: compact ? 4 : 6),
          buildTabButton(
            key: const Key('model_hub_tab_image_gen'),
            index: 2,
            icon: Icons.palette_rounded,
            title: '剧情生图',
            countLabel: imageGenBadge,
          ),
        ],
      ),
    );
  }

  Widget _buildSectionPanel(
    TavernThemeTokens tokens, {
    required String title,
    String? subtitle,
    Widget? trailing,
    required Widget child,
  }) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: tokens.surfaceElevated.withOpacityCompat(
          tokens.isDark ? 0.78 : 0.92,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: tokens.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: tokens.primaryText,
                      ),
                    ),
                    if (subtitle != null && subtitle.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 12.6,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (trailing != null) ...[
                const SizedBox(width: 8),
                trailing,
              ],
            ],
          ),
          const SizedBox(height: 14),
          child,
        ],
      ),
    );
  }

  Widget _buildBadge(
    TavernThemeTokens tokens,
    String text, {
    required Color fg,
    required Color bg,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11.6,
          fontWeight: FontWeight.w700,
          color: fg,
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // Tab 0：云端对话大模型接口面板
  // ═══════════════════════════════════════════════════════════

  Widget _buildLlmConnectPanel(
    TavernThemeTokens tokens,
    TavernUser? user,
  ) {
    final savedModels = user?.savedLlmModels ?? const <SavedLlmModelItem>[];
    final savedSet = savedModels
        .map((e) => '${e.baseUrl.toLowerCase()}|${e.model}')
        .toSet();
    final currentUrlKey = _llmBaseUrlCtrl.text
        .trim()
        .replaceAll(RegExp(r'/+$'), '')
        .toLowerCase();
    final q = _llmSearchCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _llmCandidateModels
        : _llmCandidateModels
            .where((m) => m.id.toLowerCase().contains(q))
            .toList();

    return _buildSectionPanel(
      tokens,
      title: '连接对话 API 密钥并勾选模型',
      subtitle: '同一 Key 可自由勾选 1、2、3 或多个喜欢的模型一起保存，也支持添加多套不同 Key 的模型',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: _llmChannelPresets.map((preset) {
              final active =
                  _llmBaseUrlCtrl.text.trim().toLowerCase() ==
                  preset.url.toLowerCase();
              return ActionChip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  preset.label,
                  style: TextStyle(
                    fontSize: 12.6,
                    fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                    color: active ? tokens.accent : tokens.primaryText,
                  ),
                ),
                side: BorderSide(
                  color: active
                      ? tokens.accent.withOpacityCompat(0.75)
                      : tokens.glassBorder,
                ),
                backgroundColor: active
                    ? tokens.accent.withOpacityCompat(0.14)
                    : tokens.surfaceGlass.withOpacityCompat(0.5),
                onPressed: () {
                  setState(() {
                    _llmBaseUrlCtrl.text = preset.url;
                  });
                },
              );
            }).toList(),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('llm_base_url_field'),
            controller: _llmBaseUrlCtrl,
            style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
            decoration: InputDecoration(
              labelText: 'OpenAI 兼容接口地址 (Base URL)',
              hintText: '如 https://api.deepseek.com/v1',
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('llm_api_key_field'),
            controller: _llmApiKeyCtrl,
            obscureText: _llmObscureKey,
            style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
            decoration: InputDecoration(
              labelText: 'API Key（如 sk-...）',
              hintText: (user?.hasCustomLlm ?? false)
                  ? '同渠道留空自动复用已保存 Key，换新 Key 直接填写'
                  : '请输入上游 API Key',
              isDense: true,
              suffixIcon: IconButton(
                tooltip: _llmObscureKey ? '显示密钥' : '隐藏密钥',
                icon: Icon(
                  _llmObscureKey
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                onPressed: () =>
                    setState(() => _llmObscureKey = !_llmObscureKey),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 42,
            child: OutlinedButton.icon(
              key: const Key('llm_query_btn'),
              onPressed: _llmQuerying ? null : _queryLlmModels,
              icon: _llmQuerying
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.manage_search_rounded, size: 18),
              label: Text(_llmQuerying ? '正在拉取该 Key 下的模型…' : '查询该 Key 下的可用模型'),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('llm_manual_model_field'),
                  controller: _llmManualModelCtrl,
                  onSubmitted: (_) => _addManualLlmCandidate(),
                  style: TextStyle(fontSize: 13, color: tokens.primaryText),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '手动输入模型名加入勾选（如 deepseek-chat，可逗号分隔）',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                key: const Key('llm_add_manual_btn'),
                onPressed: _addManualLlmCandidate,
                child: const Text('加入勾选'),
              ),
            ],
          ),
          if (_llmQueryNotice != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.accent.withOpacityCompat(0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: tokens.accent.withOpacityCompat(0.28),
                ),
              ),
              child: Text(
                _llmQueryNotice!,
                style: TextStyle(fontSize: 12, color: tokens.primaryText),
              ),
            ),
          ],
          if (_llmCandidateModels.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '勾选要保存的模型（已选 ${_llmSelectedIds.length} 个）',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: () {
                    setState(() {
                      for (final m in filtered.take(30)) {
                        _llmSelectedIds.add(m.id);
                      }
                    });
                  },
                  child: const Text('勾选当前', style: TextStyle(fontSize: 12)),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: _llmSelectedIds.isEmpty
                      ? null
                      : () => setState(() => _llmSelectedIds.clear()),
                  child: const Text('清空', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            if (_llmCandidateModels.length > 5) ...[
              const SizedBox(height: 6),
              TextField(
                controller: _llmSearchCtrl,
                onChanged: (_) => setState(() {}),
                style: TextStyle(fontSize: 12.5, color: tokens.primaryText),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 17),
                  hintText: '搜索筛选模型（如 claude / gemini / deepseek / gpt）…',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: Container(
                decoration: BoxDecoration(
                  color: tokens.surfaceGlass.withOpacityCompat(
                    tokens.isDark ? 0.45 : 0.65,
                  ),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: tokens.glassBorder),
                ),
                child: filtered.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          '没有匹配「${_llmSearchCtrl.text.trim()}」的模型',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.secondaryText,
                          ),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => Divider(
                          height: 1,
                          color: tokens.glassBorder.withOpacityCompat(0.55),
                        ),
                        itemBuilder: (context, index) {
                          final opt = filtered[index];
                          final checked = _llmSelectedIds.contains(opt.id);
                          final alreadySaved = savedSet
                              .contains('$currentUrlKey|${opt.id}');
                          return Material(
                            color: checked
                                ? tokens.accent.withOpacityCompat(0.10)
                                : Colors.transparent,
                            child: InkWell(
                              onTap: () {
                                setState(() {
                                  if (checked) {
                                    _llmSelectedIds.remove(opt.id);
                                  } else {
                                    _llmSelectedIds.add(opt.id);
                                  }
                                });
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: Checkbox(
                                        value: checked,
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        onChanged: (v) {
                                          setState(() {
                                            if (v == true) {
                                              _llmSelectedIds.add(opt.id);
                                            } else {
                                              _llmSelectedIds.remove(opt.id);
                                            }
                                          });
                                        },
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        opt.id,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: checked
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                          color: tokens.primaryText,
                                        ),
                                      ),
                                    ),
                                    if (alreadySaved) ...[
                                      const SizedBox(width: 6),
                                      _buildBadge(
                                        tokens,
                                        '已保存',
                                        fg: Colors.tealAccent.shade400,
                                        bg: Colors.teal.withOpacityCompat(0.18),
                                      ),
                                    ],
                                    const SizedBox(width: 6),
                                    _buildBadge(
                                      tokens,
                                      opt.contextBadge,
                                      fg: tokens.accent,
                                      bg: tokens.accent.withOpacityCompat(0.14),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 44,
              child: FilledButton.icon(
                key: const Key('llm_batch_save_btn'),
                onPressed: _llmSaving || _llmSelectedIds.isEmpty
                    ? null
                    : _batchSaveSelectedLlmModels,
                icon: _llmSaving
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.playlist_add_check_rounded, size: 19),
                label: Text(
                  _llmSelectedIds.isEmpty
                      ? '请先勾选至少 1 个模型保存'
                      : '保存已勾选的 ${_llmSelectedIds.length} 个模型（默认启用）',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildGlobalFallbackLlmCard(
    TavernThemeTokens tokens,
    GlobalDefaultLlmInfo globalLlm, {
    bool isPrimarySlot = true,
  }) {
    final active = globalLlm.isActive;
    final cardBorder = active
        ? tokens.accent.withOpacityCompat(0.82)
        : tokens.accent.withOpacityCompat(0.32);
    final cardBg = active
        ? tokens.accent.withOpacityCompat(tokens.isDark ? 0.16 : 0.11)
        : tokens.surfaceGlass.withOpacityCompat(tokens.isDark ? 0.56 : 0.80);

    return Material(
      key: isPrimarySlot
          ? const Key('global_default_llm_card')
          : Key('global_default_llm_card_${globalLlm.model}'),
      color: cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: cardBorder, width: active ? 1.35 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  Icons.shield_rounded,
                  size: 18,
                  color: tokens.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    globalLlm.model,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                _buildBadge(
                  tokens,
                  active ? '当前兜底使用中' : '全局永久兜底',
                  fg: active ? tokens.accent : Colors.amber.shade400,
                  bg: active
                      ? tokens.accent.withOpacityCompat(0.18)
                      : Colors.amber.withOpacityCompat(0.16),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '站长全局保存 · 所有人永久显示（不可删除）',
                  style: TextStyle(
                    fontSize: 12.6,
                    color: tokens.secondaryText,
                  ),
                ),
                _buildBadge(
                  tokens,
                  globalLlm.contextBadge,
                  fg: tokens.accent,
                  bg: tokens.accent.withOpacityCompat(0.12),
                ),
              ],
            ),
            const SizedBox(height: 5),
            Text(
              '个人 API Key 失效、超额或限流时，可随时一键切回全局保存模型继续对话，不会删除你已保存的个人模型。',
              style: TextStyle(
                fontSize: 12.2,
                height: 1.4,
                color: tokens.secondaryText,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: active
                        ? Text(
                            '当前聊天室正由全局保存模型兜底运行',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.6,
                              fontWeight: FontWeight.w700,
                              color: tokens.accent,
                            ),
                          )
                        : OutlinedButton.icon(
                            key: isPrimarySlot
                                ? const Key('use_global_default_llm_btn')
                                : Key('use_global_default_llm_btn_${globalLlm.model}'),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 5,
                              ),
                            ),
                            onPressed: () =>
                                _activateGlobalDefaultLlm(globalLlm.model),
                            icon: const Icon(Icons.shield_outlined, size: 15),
                            label: const Text(
                              '切换为全局兜底',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12),
                            ),
                          ),
                  ),
                ),
                const SizedBox(width: 6),
                _buildBadge(
                  tokens,
                  '永久启用',
                  fg: Colors.green.shade400,
                  bg: Colors.green.withOpacityCompat(0.16),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildOfficialGlobalLlmCard(
    TavernThemeTokens tokens, {
    required Map<String, dynamic> model,
    required bool isCurrentActive,
  }) {
    final id = (model['id'] ?? '').toString();
    final dName = (model['displayName'] ?? model['modelName'] ?? '官方模型')
        .toString();
    final rawModel = (model['modelName'] ?? '').toString();
    final inP = (model['inputPricePerM'] as num?)?.toDouble() ?? 0.0;
    final ctx = (model['contextLimitTokens'] as num?)?.toInt() ?? 131072;

    return Material(
      color: isCurrentActive
          ? tokens.accent.withOpacityCompat(tokens.isDark ? 0.14 : 0.09)
          : tokens.surfaceGlass.withOpacityCompat(tokens.isDark ? 0.50 : 0.74),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(15),
        side: BorderSide(
          color: isCurrentActive
              ? tokens.accent.withOpacityCompat(0.75)
              : tokens.glassBorder,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 12, 10),
        child: Row(
          children: [
            Icon(
              isCurrentActive
                  ? Icons.check_circle_rounded
                  : Icons.cloud_done_outlined,
              size: 18,
              color: isCurrentActive ? tokens.accent : tokens.secondaryAccent,
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    dName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '官方全局模型 · $rawModel · ¥${inP.toStringAsFixed(2)}/M · ${LlmModelOption.formatContextBadge(ctx)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.2,
                      color: tokens.secondaryText,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (isCurrentActive)
              _buildBadge(
                tokens,
                '当前使用',
                fg: tokens.accent,
                bg: tokens.accent.withOpacityCompat(0.18),
              )
            else
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                ),
                onPressed: () => _activateOfficialGlobalLlm(id, dName),
                child: const Text('设为当前', style: TextStyle(fontSize: 12.6)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSavedLlmListPanel(
    TavernThemeTokens tokens,
    TavernUser? user,
  ) {
    final savedModels = user?.savedLlmModels ?? const <SavedLlmModelItem>[];
    final enabledCount = savedModels.where((m) => m.enabled).length;
    final globalLlm = user?.globalDefaultLlm ?? GlobalDefaultLlmInfo.fallback;
    final globalLlms = user?.effectiveGlobalDefaultLlms ?? [globalLlm];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionPanel(
          tokens,
          title: '全局保存的兜底模型（永久显示）',
          subtitle: '所有人永久可见、不可删除；当你的个人 Key 失效时可随时切换兜底',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              ...globalLlms.asMap().entries.map((entry) {
                final idx = entry.key;
                final gm = entry.value;
                return Padding(
                  padding: EdgeInsets.only(
                    bottom: idx == globalLlms.length - 1 ? 0 : 8,
                  ),
                  child: _buildGlobalFallbackLlmCard(
                    tokens,
                    gm,
                    isPrimarySlot: idx == 0,
                  ),
                );
              }),
              if (_officialGlobalLlmModels.isNotEmpty) ...[
                const SizedBox(height: 10),
                ..._officialGlobalLlmModels.map((om) {
                  final omId = (om['id'] ?? '').toString();
                  final active = user?.llmChannelMode == 'official' &&
                      user?.officialModelId == omId;
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: _buildOfficialGlobalLlmCard(
                      tokens,
                      model: om,
                      isCurrentActive: active,
                    ),
                  );
                }),
              ],
            ],
          ),
        ),
        const SizedBox(height: 14),
        _buildSectionPanel(
          tokens,
          title: '我保存的对话大模型（$enabledCount / ${savedModels.length} 启用）',
          subtitle: '每条个人模型独立显示且默认启用，可随时切换当前使用、单独关闭或删除；关闭后自动从聊天室模型列表隐藏',
          child: savedModels.isEmpty
              ? Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 24,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.surfaceGlass.withOpacityCompat(0.42),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: tokens.glassBorder.withOpacityCompat(0.75),
                    ),
                  ),
                  child: Column(
                    children: [
                      Icon(
                        Icons.auto_awesome_outlined,
                        size: 30,
                        color: tokens.accent.withOpacityCompat(0.75),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '还没有保存个人对话大模型',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '当前已自动使用上方全局保存模型兜底。填入你自己的 API Key 并查询后，可勾选 1~多个喜欢的模型独立保存管理。',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                )
              : Column(
                  children: savedModels.map((item) {
                    final isCurrentActive =
                        user?.llmChannelMode != 'official' &&
                        !globalLlm.isActive &&
                        item.enabled &&
                        (item.isActive || item.id == user?.activeSavedLlmId);
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _buildSavedLlmCard(
                        tokens,
                        item: item,
                        isCurrentActive: isCurrentActive,
                      ),
                    );
                  }).toList(),
                ),
        ),
      ],
    );
  }

  Widget _buildSavedLlmCard(
    TavernThemeTokens tokens, {
    required SavedLlmModelItem item,
    required bool isCurrentActive,
  }) {
    final cardBorder = isCurrentActive
        ? tokens.accent.withOpacityCompat(0.78)
        : (item.enabled
            ? tokens.glassBorder
            : tokens.glassBorder.withOpacityCompat(0.45));
    final cardBg = isCurrentActive
        ? tokens.accent.withOpacityCompat(tokens.isDark ? 0.14 : 0.09)
        : tokens.surfaceGlass.withOpacityCompat(
            item.enabled
                ? (tokens.isDark ? 0.56 : 0.78)
                : (tokens.isDark ? 0.28 : 0.42),
          );

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 180),
      opacity: item.enabled ? 1.0 : 0.68,
      child: Material(
        color: cardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: cardBorder, width: isCurrentActive ? 1.3 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    isCurrentActive
                        ? Icons.check_circle_rounded
                        : (item.enabled
                            ? Icons.auto_awesome_rounded
                            : Icons.pause_circle_outline_rounded),
                    size: 18,
                    color: isCurrentActive
                        ? tokens.accent
                        : (item.enabled
                            ? tokens.secondaryAccent
                            : tokens.secondaryText),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.model,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _buildBadge(
                    tokens,
                    isCurrentActive
                        ? '当前使用'
                        : (item.enabled ? '已启用' : '已关闭'),
                    fg: isCurrentActive
                        ? tokens.accent
                        : (item.enabled
                            ? Colors.green.shade400
                            : tokens.secondaryText),
                    bg: isCurrentActive
                        ? tokens.accent.withOpacityCompat(0.18)
                        : (item.enabled
                            ? Colors.green.withOpacityCompat(0.16)
                            : tokens.glassBorder.withOpacityCompat(0.35)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    item.hostSummary,
                    style: TextStyle(
                      fontSize: 12.6,
                      color: tokens.secondaryText,
                    ),
                  ),
                  if (item.apiKeyMasked.isNotEmpty)
                    Text(
                      'Key: ${item.apiKeyMasked}',
                      style: TextStyle(
                        fontSize: 12.6,
                        color: tokens.secondaryText,
                      ),
                    ),
                  _buildBadge(
                    tokens,
                    item.contextBadge,
                    fg: tokens.accent,
                    bg: tokens.accent.withOpacityCompat(0.12),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: !isCurrentActive
                          ? OutlinedButton.icon(
                              key: Key('llm_activate_${item.id}'),
                              style: OutlinedButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                              ),
                              onPressed: () => _activateSavedLlm(item),
                              icon: const Icon(Icons.bolt_rounded, size: 15),
                              label: const Text(
                                '设为当前',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12),
                              ),
                            )
                          : Text(
                              '聊天室正在使用',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 12.6,
                                fontWeight: FontWeight.w600,
                                color: tokens.accent,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    item.enabled ? '启用' : '关闭',
                    style: TextStyle(
                      fontSize: 12.6,
                      color: tokens.secondaryText,
                    ),
                  ),
                  const SizedBox(width: 2),
                  Switch.adaptive(
                    key: Key('llm_switch_${item.id}'),
                    value: item.enabled,
                    onChanged: (v) => _toggleSavedLlmEnabled(item, v),
                  ),
                  IconButton(
                    key: Key('llm_delete_${item.id}'),
                    tooltip: '删除此模型',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 19,
                      color: Colors.redAccent.withOpacityCompat(0.85),
                    ),
                    onPressed: () => _deleteSavedLlm(item),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ═══════════════════════════════════════════════════════════
  // Tab 1：角色配音大模型接口面板
  // ═══════════════════════════════════════════════════════════

  Widget _buildTtsConnectPanel(
    TavernThemeTokens tokens,
    CharacterVoicePlaybackState voice,
  ) {
    final savedModels = voice.savedTtsModels;
    final savedSet = savedModels
        .map((e) => '${e.provider}|${e.baseUrl.toLowerCase()}|${e.model}')
        .toSet();
    final currentUrlKey = _ttsBaseUrlCtrl.text
        .trim()
        .replaceAll(RegExp(r'/+$'), '')
        .toLowerCase();
    final q = _ttsSearchCtrl.text.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _ttsCandidateModels
        : _ttsCandidateModels
            .where(
              (m) =>
                  m.id.toLowerCase().contains(q) ||
                  m.label.toLowerCase().contains(q),
            )
            .toList();

    return _buildSectionPanel(
      tokens,
      title: '连接配音大模型接口并勾选保存',
      subtitle: '支持 OpenAI 兼容 TTS、Gemini 情感演艺配音与 Fish Audio，一个 Key 可勾选多个配音模型独立保存',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SegmentedButton<String>(
            segments: const [
              ButtonSegment(value: 'openai', label: Text('OpenAI 兼容')),
              ButtonSegment(value: 'gemini', label: Text('Gemini 演艺')),
              ButtonSegment(value: 'fish', label: Text('Fish Audio')),
            ],
            selected: {_ttsProvider},
            onSelectionChanged: (set) {
              if (set.isNotEmpty) _switchTtsProvider(set.first);
            },
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('tts_base_url_field'),
            controller: _ttsBaseUrlCtrl,
            style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
            decoration: InputDecoration(
              labelText: '配音接口地址 (Base URL)',
              hintText: _ttsDefaultBaseUrls[_ttsProvider],
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('tts_api_key_field'),
            controller: _ttsApiKeyCtrl,
            obscureText: _ttsObscureKey,
            style: TextStyle(fontSize: 13.5, color: tokens.primaryText),
            decoration: InputDecoration(
              labelText: '配音 API Key',
              hintText: voice.userTtsConfig.hasApiKey
                  ? '同渠道留空自动复用已保存 Key（${voice.userTtsConfig.apiKeyMasked}）'
                  : '请输入该配音渠道的 API Key',
              isDense: true,
              suffixIcon: IconButton(
                tooltip: _ttsObscureKey ? '显示密钥' : '隐藏密钥',
                icon: Icon(
                  _ttsObscureKey
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                onPressed: () =>
                    setState(() => _ttsObscureKey = !_ttsObscureKey),
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('tts_default_voice_field'),
            controller: _ttsDefaultVoiceCtrl,
            onChanged: (_) => setState(() {}),
            style: TextStyle(fontSize: 13, color: tokens.primaryText),
            decoration: InputDecoration(
              labelText: '默认音色 / Reference ID（选填，可下方一键从音源库选取）',
              hintText: _ttsProvider == 'fish'
                  ? '如 Fish Audio reference_id（留空按角色声线自动匹配）'
                  : '如 nova / Aoede / Kore（留空按角色贴脸声线自动映射）',
              isDense: true,
              suffixIcon: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_ttsDefaultVoiceCtrl.text.trim().isNotEmpty)
                    IconButton(
                      tooltip: '清空固定音色',
                      icon: const Icon(Icons.clear_rounded, size: 17),
                      onPressed: () =>
                          setState(() => _ttsDefaultVoiceCtrl.clear()),
                    ),
                  Tooltip(
                    message: '打开音源库快捷选取',
                    child: IconButton(
                      key: const Key('tts_connect_open_voice_lib_icon_btn'),
                      icon: Icon(
                        Icons.library_music_rounded,
                        size: 19,
                        color: tokens.accent,
                      ),
                      onPressed: _openConnectVoiceLibrary,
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
            provider: _ttsProvider,
            model: _activeTtsConnectModelHint,
            baseUrl: _ttsBaseUrlCtrl.text.trim(),
            selectedVoiceId: _ttsDefaultVoiceCtrl.text.trim(),
            openLibraryButtonKey: const Key('tts_connect_open_voice_lib_btn'),
            onSelected: (voiceId) {
              setState(() {
                _ttsDefaultVoiceCtrl.text = voiceId;
              });
            },
            onOpenFullLibrary: _openConnectVoiceLibrary,
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: Text(
                  '上游配音异常时自动回退免费微软神经语音保底',
                  style: TextStyle(fontSize: 12, color: tokens.secondaryText),
                ),
              ),
              Switch.adaptive(
                value: _ttsFallbackToEdge,
                onChanged: (v) => setState(() => _ttsFallbackToEdge = v),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 42,
            child: OutlinedButton.icon(
              key: const Key('tts_query_btn'),
              onPressed: _ttsQuerying ? null : _queryTtsModels,
              icon: _ttsQuerying
                  ? const SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.manage_search_rounded, size: 18),
              label: Text(
                _ttsQuerying ? '正在拉取配音模型列表…' : '查询该 Key 下的可用配音模型',
              ),
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('tts_manual_model_field'),
                  controller: _ttsManualModelCtrl,
                  onSubmitted: (_) => _addManualTtsCandidate(),
                  style: TextStyle(fontSize: 13, color: tokens.primaryText),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '手动输入配音模型名加入勾选（如 gpt-4o-mini-tts）',
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              FilledButton.tonal(
                key: const Key('tts_add_manual_btn'),
                onPressed: _addManualTtsCandidate,
                child: const Text('加入勾选'),
              ),
            ],
          ),
          if (_ttsQueryNotice != null) ...[
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: tokens.accent.withOpacityCompat(0.10),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: tokens.accent.withOpacityCompat(0.28),
                ),
              ),
              child: Text(
                _ttsQueryNotice!,
                style: TextStyle(fontSize: 12, color: tokens.primaryText),
              ),
            ),
          ],
          if (_ttsCandidateModels.isNotEmpty) ...[
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '勾选要保存的配音模型（已选 ${_ttsSelectedIds.length} 个）',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  onPressed: _ttsSelectedIds.isEmpty
                      ? null
                      : () => setState(() => _ttsSelectedIds.clear()),
                  child: const Text('清空', style: TextStyle(fontSize: 12)),
                ),
              ],
            ),
            if (_ttsCandidateModels.length > 5) ...[
              const SizedBox(height: 6),
              TextField(
                controller: _ttsSearchCtrl,
                onChanged: (_) => setState(() {}),
                style: TextStyle(fontSize: 12.5, color: tokens.primaryText),
                decoration: InputDecoration(
                  isDense: true,
                  prefixIcon: const Icon(Icons.search_rounded, size: 17),
                  hintText: '筛选配音模型（如 tts / cosyvoice / gemini / speech）…',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 260),
              child: Container(
                decoration: BoxDecoration(
                  color: tokens.surfaceGlass.withOpacityCompat(
                    tokens.isDark ? 0.45 : 0.65,
                  ),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: tokens.glassBorder),
                ),
                child: filtered.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.all(16),
                        child: Text(
                          '没有匹配「${_ttsSearchCtrl.text.trim()}」的配音模型',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 12,
                            color: tokens.secondaryText,
                          ),
                        ),
                      )
                    : ListView.separated(
                        shrinkWrap: true,
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => Divider(
                          height: 1,
                          color: tokens.glassBorder.withOpacityCompat(0.55),
                        ),
                        itemBuilder: (context, index) {
                          final opt = filtered[index];
                          final checked = _ttsSelectedIds.contains(opt.id);
                          final alreadySaved = savedSet.contains(
                            '$_ttsProvider|$currentUrlKey|${opt.id}',
                          );
                          return Material(
                            color: checked
                                ? tokens.accent.withOpacityCompat(0.10)
                                : Colors.transparent,
                            child: InkWell(
                              onTap: () {
                                setState(() {
                                  if (checked) {
                                    _ttsSelectedIds.remove(opt.id);
                                  } else {
                                    _ttsSelectedIds.add(opt.id);
                                  }
                                });
                              },
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 7,
                                ),
                                child: Row(
                                  children: [
                                    SizedBox(
                                      width: 24,
                                      height: 24,
                                      child: Checkbox(
                                        value: checked,
                                        materialTapTargetSize:
                                            MaterialTapTargetSize.shrinkWrap,
                                        onChanged: (v) {
                                          setState(() {
                                            if (v == true) {
                                              _ttsSelectedIds.add(opt.id);
                                            } else {
                                              _ttsSelectedIds.remove(opt.id);
                                            }
                                          });
                                        },
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            opt.id,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 13,
                                              fontWeight: checked
                                                  ? FontWeight.w700
                                                  : FontWeight.w500,
                                              color: tokens.primaryText,
                                            ),
                                          ),
                                          if (opt.label.isNotEmpty &&
                                              opt.label != opt.id)
                                            Text(
                                              opt.label,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: TextStyle(
                                                fontSize: 12.2,
                                                color: tokens.secondaryText,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                    if (alreadySaved) ...[
                                      const SizedBox(width: 6),
                                      _buildBadge(
                                        tokens,
                                        '已保存',
                                        fg: Colors.tealAccent.shade400,
                                        bg: Colors.teal.withOpacityCompat(0.18),
                                      ),
                                    ] else if (opt.recommended) ...[
                                      const SizedBox(width: 6),
                                      _buildBadge(
                                        tokens,
                                        '语音推荐',
                                        fg: tokens.accent,
                                        bg: tokens.accent
                                            .withOpacityCompat(0.14),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 44,
              child: FilledButton.icon(
                key: const Key('tts_batch_save_btn'),
                onPressed: _ttsSaving || _ttsSelectedIds.isEmpty
                    ? null
                    : _batchSaveSelectedTtsModels,
                icon: _ttsSaving
                    ? const SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Icon(Icons.playlist_add_check_rounded, size: 19),
                label: Text(
                  _ttsSelectedIds.isEmpty
                      ? '请先勾选至少 1 个配音模型保存'
                      : '保存已勾选的 ${_ttsSelectedIds.length} 个配音模型（默认启用）',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildBuiltinTtsCard(
    TavernThemeTokens tokens,
    BuiltinTtsModelItem item,
  ) {
    final active = item.isActive;
    final cardBorder = active
        ? tokens.accent.withOpacityCompat(0.82)
        : tokens.accent.withOpacityCompat(0.32);
    final cardBg = active
        ? tokens.accent.withOpacityCompat(tokens.isDark ? 0.16 : 0.11)
        : tokens.surfaceGlass.withOpacityCompat(tokens.isDark ? 0.56 : 0.80);

    return Material(
      key: Key('builtin_tts_card_${item.target}'),
      color: cardBg,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: cardBorder, width: active ? 1.35 : 1),
      ),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  item.target == 'edge'
                      ? Icons.spatial_audio_off_rounded
                      : Icons.shield_rounded,
                  size: 18,
                  color: tokens.accent,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    item.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                      color: tokens.primaryText,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                _buildBadge(
                  tokens,
                  active ? '当前兜底使用中' : item.badge,
                  fg: active ? tokens.accent : Colors.tealAccent.shade400,
                  bg: active
                      ? tokens.accent.withOpacityCompat(0.18)
                      : Colors.teal.withOpacityCompat(0.16),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              item.description.isNotEmpty
                  ? item.description
                  : '永久显示、不可删除；个人配音 Key 失效时可一键切回免费保底，不删不改已保存的个人配音模型。',
              style: TextStyle(
                fontSize: 12.6,
                height: 1.4,
                color: tokens.secondaryText,
              ),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: active
                        ? Text(
                            '当前角色配音正由免费/全局兜底驱动',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.6,
                              fontWeight: FontWeight.w700,
                              color: tokens.accent,
                            ),
                          )
                        : OutlinedButton.icon(
                            key: Key('use_builtin_tts_${item.target}_btn'),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 5,
                              ),
                            ),
                            onPressed: () => _activateBuiltinTts(item),
                            icon: const Icon(Icons.shield_outlined, size: 15),
                            label: Text(
                              item.target == 'edge' ? '切换免费微软兜底' : '切换全局官方兜底',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(fontSize: 12),
                            ),
                          ),
                  ),
                ),
                IconButton(
                  key: Key('audition_builtin_tts_${item.target}_btn'),
                  tooltip: '试听该兜底配音',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(
                    Icons.play_circle_outline_rounded,
                    size: 19,
                    color: tokens.accent,
                  ),
                  onPressed: () => _auditionBuiltinTts(item),
                ),
                _buildBadge(
                  tokens,
                  '永久启用',
                  fg: Colors.green.shade400,
                  bg: Colors.green.withOpacityCompat(0.16),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSavedTtsListPanel(
    TavernThemeTokens tokens,
    CharacterVoicePlaybackState voice,
  ) {
    final savedModels = voice.savedTtsModels;
    final enabledCount = savedModels.where((m) => m.enabled).length;
    final builtins = voice.builtinTtsModels.isNotEmpty
        ? voice.builtinTtsModels
        : const [BuiltinTtsModelItem.freeEdgeDefault];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildSectionPanel(
          tokens,
          title: '内置免费与全局兜底配音（永久显示）',
          subtitle: '免费的微软神经语音对所有人永久显示且不可删除，个人配音 Key 失效时可一键切回',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                decoration: BoxDecoration(
                  color: tokens.accent.withOpacityCompat(0.11),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: tokens.accent.withOpacityCompat(0.32),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.graphic_eq_rounded,
                      size: 17,
                      color: tokens.accent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '当前实际发声引擎：${voice.activeEngineDisplayName}',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              ...builtins.map(
                (b) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: _buildBuiltinTtsCard(tokens, b),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        _buildSectionPanel(
          tokens,
          title: '我保存的配音大模型（$enabledCount / ${savedModels.length} 启用）',
          subtitle: '每条个人配音模型独立保存且默认启用，可随时开关、设为当前使用或删除',
          child: savedModels.isEmpty
              ? Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 22,
                  ),
                  decoration: BoxDecoration(
                    color: tokens.surfaceGlass.withOpacityCompat(0.42),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: tokens.glassBorder.withOpacityCompat(0.75),
                    ),
                  ),
                  child: Column(
                    children: [
                      Icon(
                        Icons.record_voice_over_outlined,
                        size: 30,
                        color: tokens.accent.withOpacityCompat(0.75),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        '尚未保存个人私有配音模型',
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '上方免费的微软神经语音已为你永久兜底开启。如需更丰富的演艺声线，可在左侧填入自己的 TTS Key 并勾选多个模型保存。',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.5,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                )
              : Column(
                  children: savedModels
                      .map(
                        (item) => Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: _buildSavedTtsCard(
                            tokens,
                            item: item,
                            isCurrentActive:
                                item.enabled &&
                                voice.activeTtsModelId !=
                                    BuiltinTtsModelItem.freeEdgeId &&
                                voice.activeTtsModelId !=
                                    BuiltinTtsModelItem.officialId &&
                                (item.isActive ||
                                    item.id == voice.activeTtsModelId),
                          ),
                        ),
                      )
                      .toList(),
                ),
        ),
      ],
    );
  }

  Widget _buildSavedTtsCard(
    TavernThemeTokens tokens, {
    required SavedTtsModelItem item,
    required bool isCurrentActive,
  }) {
    final cardBorder = isCurrentActive
        ? tokens.accent.withOpacityCompat(0.78)
        : (item.enabled
            ? tokens.glassBorder
            : tokens.glassBorder.withOpacityCompat(0.45));
    final cardBg = isCurrentActive
        ? tokens.accent.withOpacityCompat(tokens.isDark ? 0.14 : 0.09)
        : tokens.surfaceGlass.withOpacityCompat(
            item.enabled
                ? (tokens.isDark ? 0.56 : 0.78)
                : (tokens.isDark ? 0.28 : 0.42),
          );

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 180),
      opacity: item.enabled ? 1.0 : 0.68,
      child: Material(
        color: cardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
          side: BorderSide(color: cardBorder, width: isCurrentActive ? 1.3 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    isCurrentActive
                        ? Icons.record_voice_over_rounded
                        : (item.enabled
                            ? Icons.graphic_eq_rounded
                            : Icons.voice_over_off_outlined),
                    size: 18,
                    color: isCurrentActive
                        ? tokens.accent
                        : (item.enabled
                            ? tokens.secondaryAccent
                            : tokens.secondaryText),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.model,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _buildBadge(
                    tokens,
                    isCurrentActive
                        ? '当前使用'
                        : (item.enabled ? '已启用' : '已关闭'),
                    fg: isCurrentActive
                        ? tokens.accent
                        : (item.enabled
                            ? Colors.green.shade400
                            : tokens.secondaryText),
                    bg: isCurrentActive
                        ? tokens.accent.withOpacityCompat(0.18)
                        : (item.enabled
                            ? Colors.green.withOpacityCompat(0.16)
                            : tokens.glassBorder.withOpacityCompat(0.35)),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  _buildBadge(
                    tokens,
                    item.providerDisplayName,
                    fg: tokens.accent,
                    bg: tokens.accent.withOpacityCompat(0.12),
                  ),
                  Text(
                    item.hostSummary,
                    style: TextStyle(
                      fontSize: 12.6,
                      color: tokens.secondaryText,
                    ),
                  ),
                  if (item.apiKeyMasked.isNotEmpty)
                    Text(
                      'Key: ${item.apiKeyMasked}',
                      style: TextStyle(
                        fontSize: 12.6,
                        color: tokens.secondaryText,
                      ),
                    ),
                  if (item.defaultVoice.isNotEmpty)
                    Text(
                      '默认音色: ${item.defaultVoice}',
                      style: TextStyle(
                        fontSize: 12.6,
                        color: tokens.secondaryText,
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!isCurrentActive)
                          OutlinedButton.icon(
                            key: Key('tts_activate_${item.id}'),
                            style: OutlinedButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                                vertical: 4,
                              ),
                            ),
                            onPressed: () => _activateSavedTts(item),
                            icon: const Icon(Icons.bolt_rounded, size: 15),
                            label: const Text(
                              '设为当前',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 12),
                            ),
                          )
                        else
                          Text(
                            '当前配音生效中',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.6,
                              fontWeight: FontWeight.w600,
                              color: tokens.accent,
                            ),
                          ),
                        const SizedBox(width: 4),
                        Tooltip(
                          message: '从音源库快捷更换默认音色',
                          child: TextButton.icon(
                            key: Key('tts_pick_voice_${item.id}'),
                            style: TextButton.styleFrom(
                              visualDensity: VisualDensity.compact,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 4,
                              ),
                              foregroundColor: tokens.accent,
                            ),
                            onPressed: () => _pickVoiceForSavedTts(item),
                            icon: const Icon(
                              Icons.library_music_rounded,
                              size: 15,
                            ),
                            label: const Text(
                              '选音色',
                              style: TextStyle(
                                fontSize: 11.8,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: '试听该配音引擎',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.play_circle_outline_rounded,
                            size: 19,
                            color: tokens.accent,
                          ),
                          onPressed: () => _auditionSavedTts(item),
                        ),
                        Text(
                          item.enabled ? '启用' : '关闭',
                          style: TextStyle(
                            fontSize: 12.6,
                            color: tokens.secondaryText,
                          ),
                        ),
                        const SizedBox(width: 2),
                        Switch.adaptive(
                          key: Key('tts_switch_${item.id}'),
                          value: item.enabled,
                          onChanged: (v) => _toggleSavedTtsEnabled(item, v),
                        ),
                        IconButton(
                          key: Key('tts_delete_${item.id}'),
                          tooltip: '删除此配音模型',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 19,
                            color: Colors.redAccent.withOpacityCompat(0.85),
                          ),
                          onPressed: () => _deleteSavedTts(item),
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
    );
  }

  Widget _buildGuestNoticeBanner(TavernThemeTokens tokens) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: tokens.accent.withOpacityCompat(0.11),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.accent.withOpacityCompat(0.32)),
      ),
      child: Row(
        children: [
          Icon(Icons.cloud_off_rounded, size: 17, color: tokens.accent),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '当前为游客本地体验模式，所保存的模型仅在本次会话生效；登录正式账号后所有模型与密钥将加密同步到云端，多端漫游共用。',
              style: TextStyle(
                fontSize: 12,
                color: tokens.primaryText,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final desktop = isDesktopTavernLayout(context);
    final user = ref.watch(authControllerProvider).user;
    final voice = ref.watch(characterVoiceProvider);
    final imgGenState = ref.watch(imageGenControllerProvider);

    final llmTotal = user?.savedLlmModels.length ?? 0;
    final llmEnabled = user?.enabledSavedLlmModels.length ?? 0;
    final ttsTotal = voice.savedTtsModels.length;
    final ttsEnabled = voice.enabledSavedTtsModels.length;
    final imageGenBadge =
        imgGenState.config.channelMode == 'official' ? '官方' : '自带';

    final tabBar = _buildTabBar(
      tokens,
      llmEnabledCount: llmEnabled,
      llmTotalCount: llmTotal,
      ttsEnabledCount: ttsEnabled,
      ttsTotalCount: ttsTotal,
      imageGenBadge: imageGenBadge,
    );

    final Widget? leftPanel = _activeTab == 2
        ? null
        : (_activeTab == 0
            ? _buildLlmConnectPanel(tokens, user)
            : _buildTtsConnectPanel(tokens, voice));
    final Widget? rightPanel = _activeTab == 2
        ? null
        : (_activeTab == 0
            ? _buildSavedLlmListPanel(tokens, user)
            : _buildSavedTtsListPanel(tokens, voice));

    final bodyContent = SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        desktop ? 22 : 14,
        desktop ? 16 : 12,
        desktop ? 22 : 14,
        28,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          tabBar,
          if (supportsLocalSubscription && _activeTab == 0) ...[
            const SizedBox(height: 12),
            ValueListenableBuilder<LocalSubscriptionState>(
              valueListenable: localSubscriptionManager.stateNotifier,
              builder: (context, subState, _) {
                Widget buildSubCard({
                  required LocalSubscriptionKind kind,
                  required IconData icon,
                  required String title,
                  required String idleSubtitle,
                }) {
                  final active = subState.kind == kind && subState.isActive;
                  String quotaTag = '';
                  if (active &&
                      kind == LocalSubscriptionKind.gemini &&
                      subState.quota != null) {
                    final f5 = double.tryParse(
                        subState.quota!['remaining_5h_fraction']?.toString() ??
                            '');
                    final fw = double.tryParse(
                        subState.quota!['remaining_weekly_fraction']
                                ?.toString() ??
                            '');
                    if (f5 != null || fw != null) {
                      final p5 = f5 == null ? '—' : '${(f5 * 100).round()}%';
                      final pw = fw == null ? '—' : '${(fw * 100).round()}%';
                      quotaTag = '5h $p5 | 周 $pw';
                    }
                  }
                  return Material(
                    color: Colors.transparent,
                    child: InkWell(
                      borderRadius: BorderRadius.circular(14),
                      onTap: () async {
                        final changed = await showLocalSubscriptionDialog(
                          context,
                          kind: kind,
                        );
                        if (changed && context.mounted) {
                          final now = localSubscriptionManager.state;
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                now.kind == kind && now.isActive
                                    ? '已接入本机 $title：${now.activeModelName}（继续使用当前客户端）'
                                    : '已断开本机 $title，切回原有云端/API 模型',
                              ),
                            ),
                          );
                        }
                      },
                      child: Container(
                        padding: const EdgeInsets.fromLTRB(13, 11, 12, 11),
                        decoration: BoxDecoration(
                          color: active
                              ? tokens.accent.withOpacityCompat(0.11)
                              : tokens.surfaceElevated.withOpacityCompat(0.74),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: active
                                ? tokens.accent.withOpacityCompat(0.48)
                                : tokens.glassBorder.withOpacityCompat(0.55),
                            width: active ? 1.15 : 0.85,
                          ),
                        ),
                        child: Row(
                          children: [
                            Container(
                              width: 34,
                              height: 34,
                              decoration: BoxDecoration(
                                color: tokens.accent
                                    .withOpacityCompat(active ? 0.20 : 0.11),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Icon(
                                icon,
                                size: 18,
                                color: tokens.accent,
                              ),
                            ),
                            const SizedBox(width: 11),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    children: [
                                      Flexible(
                                        child: Text(
                                          title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13.4,
                                            fontWeight: FontWeight.w700,
                                            color: tokens.primaryText,
                                          ),
                                        ),
                                      ),
                                      if (active) ...[
                                        const SizedBox(width: 6),
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 6,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: const Color(0xFF10B981)
                                                .withOpacityCompat(0.16),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                          ),
                                          child: Text(
                                            subState.needsChatGptReconnect ? '需重连' : '已直连',
                                            style: const TextStyle(
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w700,
                                              color: Color(0xFF10B981),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  const SizedBox(height: 2.5),
                                  Text(
                                    active
                                        ? (quotaTag.isNotEmpty
                                            ? '${subState.activeModelName} ($quotaTag)'
                                            : '当前模型：${subState.activeModelName}')
                                        : idleSubtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.8,
                                      color: active
                                          ? tokens.accent
                                          : tokens.secondaryText,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            if (active)
                              TextButton(
                                style: TextButton.styleFrom(
                                  visualDensity: VisualDensity.compact,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                  ),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  foregroundColor: Colors.redAccent,
                                ),
                                onPressed: () {
                                  localSubscriptionManager.disconnect();
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('已断开本机 $title，切回云端/API 模型'),
                                    ),
                                  );
                                },
                                child: const Text(
                                  '断开',
                                  style: TextStyle(fontSize: 12),
                                ),
                              )
                            else
                              Icon(
                                Icons.chevron_right_rounded,
                                size: 18,
                                color: tokens.secondaryText,
                              ),
                          ],
                        ),
                      ),
                    ),
                  );
                }

                final geminiCard = buildSubCard(
                  kind: LocalSubscriptionKind.gemini,
                  icon: Icons.auto_awesome_rounded,
                  title: 'Gemini 订阅',
                  idleSubtitle: '通过本机反重力 CLI 直连，保留原有账号与角色卡',
                );
                final chatGptCard = buildSubCard(
                  kind: LocalSubscriptionKind.chatgpt,
                  icon: Icons.computer_rounded,
                  title: 'ChatGPT 订阅',
                  idleSubtitle: '在当前客户端直连 ChatGPT 订阅，不扣钱包',
                );

                return Container(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                  decoration: BoxDecoration(
                    color: tokens.surfaceElevated.withOpacityCompat(0.52),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: tokens.glassBorder.withOpacityCompat(0.55),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.hub_rounded,
                            size: 15,
                            color: tokens.accent,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '本机订阅直连（原客户端可用，不扣酒馆钱包）',
                            style: TextStyle(
                              fontSize: 12.4,
                              fontWeight: FontWeight.w700,
                              color: tokens.primaryText,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      if (desktop)
                        Row(
                          children: [
                            Expanded(child: geminiCard),
                            const SizedBox(width: 12),
                            Expanded(child: chatGptCard),
                          ],
                        )
                      else ...[
                        geminiCard,
                        const SizedBox(height: 8),
                        chatGptCard,
                      ],
                    ],
                  ),
                );
              },
            ),
          ],
          if (user == null || user.isGuest) ...[
            const SizedBox(height: 12),
            _buildGuestNoticeBanner(tokens),
          ],
          const SizedBox(height: 14),
          if (_activeTab == 2)
            const ImageGenSettingsPanel()
          else if (desktop)
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 5, child: leftPanel!),
                const SizedBox(width: 16),
                Expanded(flex: 6, child: rightPanel!),
              ],
            )
          else ...[
            leftPanel!,
            const SizedBox(height: 14),
            rightPanel!,
          ],
        ],
      ),
    );

    if (desktop) {
      return Scaffold(
        backgroundColor: tokens.scaffoldBg,
        body: DesktopPageStageWrapper(
          maxWidth: 1240,
          stageKey: const Key('desktop_model_hub_stage'),
          title: '模型与语音接口',
          subtitle: '对话大模型 API、角色配音接口与剧情生图工坊统一管理 · 多选保存 · 双通道按需切换',
          glyph: TavernVectorGlyph.modelHub,
          child: bodyContent,
        ),
      );
    }

    return Scaffold(
      backgroundColor: tokens.scaffoldBg,
      appBar: AppBar(
        backgroundColor: tokens.scaffoldBg,
        foregroundColor: tokens.primaryText,
        title: const Text(
          '模型与语音接口',
          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
        ),
      ),
      body: TavernTabletContentConstraint(
        maxWidth: 760,
        horizontalPadding: 16,
        child: bodyContent,
      ),
    );
  }
}
