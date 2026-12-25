import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/platform/local_subscription_service.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../chat/presentation/widgets/chat_input_bar.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../plugins/presentation/plugin_controller.dart';
import '../../worldbook/presentation/worldbook_controller.dart';

/// 上游模型条目（含模型 ID 与自动识别的上下文窗口大小）
@immutable
class LlmModelOption {
  const LlmModelOption({
    required this.id,
    required this.contextTokens,
  });

  final String id;
  final int contextTokens;

  static String formatContextBadge(int tokens) {
    if (tokens >= 1000000) {
      final m = tokens / 1048576.0;
      return (m - m.round()).abs() < 0.08
          ? '${m.round()}M'
          : '${m.toStringAsFixed(1)}M';
    }
    if (tokens == 200000) return '200K';
    if (tokens >= 10000) {
      final k = tokens / 1024.0;
      if ((k - k.round()).abs() < 0.5) return '${k.round()}K';
      return '${(tokens / 1000.0).round()}K';
    }
    return '${(tokens / 1000.0).toStringAsFixed(0)}K';
  }

  String get contextBadge => formatContextBadge(contextTokens);
}

/// 玩家个人已保存的对话大模型条目（支持多 Key 混存、独立启用/关闭、一键切换与删除）
@immutable
class SavedLlmModelItem {
  const SavedLlmModelItem({
    required this.id,
    required this.label,
    required this.model,
    required this.baseUrl,
    this.apiKeyMasked = '',
    this.hasApiKey = false,
    this.contextTokens = 131072,
    this.enabled = true,
    this.isActive = false,
  });

  final String id;
  final String label;
  final String model;
  final String baseUrl;
  final String apiKeyMasked;
  final bool hasApiKey;
  final int contextTokens;
  final bool enabled;
  final bool isActive;

  String get contextBadge => LlmModelOption.formatContextBadge(contextTokens);

  String get hostSummary {
    final clean = baseUrl.trim();
    if (clean.isEmpty) return '默认渠道';
    final uri = Uri.tryParse(clean);
    if (uri != null && uri.host.isNotEmpty) return uri.host;
    return clean;
  }

  factory SavedLlmModelItem.fromJson(Map<String, dynamic> j) {
    final model = (j['model'] ?? '').toString().trim();
    final label = (j['label'] ?? model).toString().trim();
    return SavedLlmModelItem(
      id: (j['id'] ?? '').toString().trim(),
      label: label.isEmpty ? model : label,
      model: model,
      baseUrl: (j['baseUrl'] ?? '').toString().trim(),
      apiKeyMasked: (j['apiKeyMasked'] ?? '').toString().trim(),
      hasApiKey: j['hasApiKey'] == true,
      contextTokens: (j['contextTokens'] as num?)?.toInt() ?? 131072,
      enabled: j['enabled'] != false,
      isActive: j['isActive'] == true,
    );
  }

  SavedLlmModelItem copyWith({
    String? label,
    String? model,
    String? baseUrl,
    String? apiKeyMasked,
    bool? hasApiKey,
    int? contextTokens,
    bool? enabled,
    bool? isActive,
  }) {
    return SavedLlmModelItem(
      id: id,
      label: label ?? this.label,
      model: model ?? this.model,
      baseUrl: baseUrl ?? this.baseUrl,
      apiKeyMasked: apiKeyMasked ?? this.apiKeyMasked,
      hasApiKey: hasApiKey ?? this.hasApiKey,
      contextTokens: contextTokens ?? this.contextTokens,
      enabled: enabled ?? this.enabled,
      isActive: isActive ?? this.isActive,
    );
  }
}

/// 站长全局保存的兜底对话大模型信息（所有人永久显示、不可删除，个人 Key 失效时可一键切回兜底）
@immutable
class GlobalDefaultLlmInfo {
  const GlobalDefaultLlmInfo({
    this.id = '__global_default__',
    this.label = '全局保存模型（永久兜底）',
    this.model = 'deepseek-chat',
    this.contextTokens = 131072,
    this.configured = true,
    this.isDefault = true,
    this.isActive = false,
  });

  static const GlobalDefaultLlmInfo fallback = GlobalDefaultLlmInfo(
    isActive: true,
  );

  final String id;
  final String label;
  final String model;
  final int contextTokens;
  final bool configured;
  final bool isDefault;
  final bool isActive;

  String get contextBadge => LlmModelOption.formatContextBadge(contextTokens);

  factory GlobalDefaultLlmInfo.fromJson(
    Map<String, dynamic>? j, {
    bool fallbackActive = false,
  }) {
    if (j == null || j.isEmpty) {
      return GlobalDefaultLlmInfo(isActive: fallbackActive);
    }
    final model = (j['model'] ?? 'deepseek-chat').toString().trim();
    return GlobalDefaultLlmInfo(
      id: (j['id'] ?? '__global_default__').toString().trim(),
      label: (j['label'] ?? '全局保存模型（永久兜底）').toString().trim(),
      model: model.isEmpty ? 'deepseek-chat' : model,
      contextTokens: (j['contextTokens'] as num?)?.toInt() ?? 131072,
      configured: j['configured'] != false,
      isDefault: j['isDefault'] != false,
      isActive: j['isActive'] == true,
    );
  }

  GlobalDefaultLlmInfo copyWith({
    String? id,
    String? label,
    String? model,
    int? contextTokens,
    bool? configured,
    bool? isDefault,
    bool? isActive,
  }) {
    return GlobalDefaultLlmInfo(
      id: id ?? this.id,
      label: label ?? this.label,
      model: model ?? this.model,
      contextTokens: contextTokens ?? this.contextTokens,
      configured: configured ?? this.configured,
      isDefault: isDefault ?? this.isDefault,
      isActive: isActive ?? this.isActive,
    );
  }
}

/// 当前登录用户与玩家人设（{{user}}）信息
@immutable
class TavernUser {
  const TavernUser({
    required this.id,
    required this.nickname,
    required this.email,
    required this.userPersona,
    this.avatarUrl = TavernPortraitImage.defaultUserAvatar,
    this.statusText = '在线 · 墨屿酒馆',
    this.gender = '',
    this.isGuest = false,
    this.isAdmin = false,
    this.hasCustomLlm = false,
    this.customLlmBaseUrl = '',
    this.customLlmModel = '',
    this.availableLlmModels = const [],
    this.savedLlmModels = const [],
    this.activeSavedLlmId = '',
    this.globalDefaultLlm = GlobalDefaultLlmInfo.fallback,
    this.globalDefaultLlms = const [],
    this.walletBalance = 0.0,
    this.llmChannelMode = 'custom',
    this.officialModelId = '',
    this.twoFactorEnabled = false,
  });

  final String id;
  final String nickname;
  final String email;
  final String userPersona;
  final String avatarUrl;
  final String statusText;
  final String gender; // "" | "male" | "female"
  final bool isGuest;
  final bool isAdmin;
  final bool hasCustomLlm;
  final String customLlmBaseUrl;
  final String customLlmModel;
  final List<String> availableLlmModels;
  final List<SavedLlmModelItem> savedLlmModels;
  final String activeSavedLlmId;
  final GlobalDefaultLlmInfo globalDefaultLlm;
  final List<GlobalDefaultLlmInfo> globalDefaultLlms;
  final double walletBalance;

  List<GlobalDefaultLlmInfo> get effectiveGlobalDefaultLlms =>
      globalDefaultLlms.isNotEmpty ? globalDefaultLlms : [globalDefaultLlm];
  final String llmChannelMode;
  final String officialModelId;
  final bool twoFactorEnabled;

  List<SavedLlmModelItem> get enabledSavedLlmModels =>
      savedLlmModels.where((m) => m.enabled).toList(growable: false);

  SavedLlmModelItem? get activeSavedLlmItem {
    if (llmChannelMode == 'official' || globalDefaultLlm.isActive) return null;
    for (final m in savedLlmModels) {
      if (m.enabled && (m.isActive || m.id == activeSavedLlmId)) {
        return m;
      }
    }
    return null;
  }

  factory TavernUser.fromJson(Map<String, dynamic> json) {
    final rawAvatar = (json['avatarUrl'] ?? '').toString().trim();
    final rawModels = json['availableLlmModels'];
    final parsedModels = rawModels is List
        ? rawModels
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    final rawSaved = json['savedLlmModels'];
    final parsedSaved = rawSaved is List
        ? rawSaved
            .whereType<Map<String, dynamic>>()
            .map(SavedLlmModelItem.fromJson)
            .where((e) => e.id.isNotEmpty && e.model.isNotEmpty)
            .toList()
        : const <SavedLlmModelItem>[];
    final channelMode = (json['llmChannelMode'] ?? 'custom').toString();
    final customModel = (json['customLlmModel'] ?? '').toString();
    final hasCustom = json['hasCustomLlm'] == true;
    final rawGlobal = json['globalDefaultLlm'];
    final parsedGlobal = GlobalDefaultLlmInfo.fromJson(
      rawGlobal is Map<String, dynamic> ? rawGlobal : null,
      fallbackActive:
          channelMode != 'official' && !hasCustom && customModel.trim().isEmpty,
    );
    final rawGlobals = json['globalDefaultLlms'];
    final parsedGlobals = rawGlobals is List
        ? rawGlobals
            .whereType<Map<String, dynamic>>()
            .map((e) => GlobalDefaultLlmInfo.fromJson(e))
            .where((e) => e.model.isNotEmpty)
            .toList()
        : <GlobalDefaultLlmInfo>[parsedGlobal];
    return TavernUser(
      id: (json['id'] ?? '').toString(),
      nickname: (json['nickname'] ?? '旅人').toString(),
      email: (json['email'] ?? '').toString(),
      userPersona: (json['userPersona'] ?? '').toString(),
      avatarUrl: rawAvatar.isEmpty
          ? TavernPortraitImage.defaultUserAvatar
          : rawAvatar,
      statusText: (json['statusText'] ?? '在线 · 墨屿酒馆').toString(),
      gender: (json['gender'] ?? '').toString().trim().toLowerCase(),
      isAdmin: json['isAdmin'] == true,
      hasCustomLlm: hasCustom,
      customLlmBaseUrl: (json['customLlmBaseUrl'] ?? '').toString(),
      customLlmModel: customModel,
      availableLlmModels: parsedModels,
      savedLlmModels: parsedSaved,
      activeSavedLlmId: (json['activeSavedLlmId'] ?? '').toString().trim(),
      globalDefaultLlm: parsedGlobal,
      globalDefaultLlms: parsedGlobals.isEmpty ? [parsedGlobal] : parsedGlobals,
      walletBalance: (json['walletBalance'] as num?)?.toDouble() ?? 0.0,
      llmChannelMode: channelMode,
      officialModelId: (json['officialModelId'] ?? '').toString(),
      twoFactorEnabled: json['twoFactorEnabled'] == true,
    );
  }

  TavernUser copyWith({
    String? nickname,
    String? email,
    String? userPersona,
    String? avatarUrl,
    String? statusText,
    String? gender,
    bool? isGuest,
    bool? hasCustomLlm,
    String? customLlmBaseUrl,
    String? customLlmModel,
    List<String>? availableLlmModels,
    List<SavedLlmModelItem>? savedLlmModels,
    String? activeSavedLlmId,
    GlobalDefaultLlmInfo? globalDefaultLlm,
    List<GlobalDefaultLlmInfo>? globalDefaultLlms,
    double? walletBalance,
    String? llmChannelMode,
    String? officialModelId,
    bool? twoFactorEnabled,
  }) {
    return TavernUser(
      id: id,
      nickname: nickname ?? this.nickname,
      email: email ?? this.email,
      userPersona: userPersona ?? this.userPersona,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      statusText: statusText ?? this.statusText,
      gender: gender ?? this.gender,
      isGuest: isGuest ?? this.isGuest,
      isAdmin: isAdmin,
      hasCustomLlm: hasCustomLlm ?? this.hasCustomLlm,
      customLlmBaseUrl: customLlmBaseUrl ?? this.customLlmBaseUrl,
      customLlmModel: customLlmModel ?? this.customLlmModel,
      availableLlmModels: availableLlmModels ?? this.availableLlmModels,
      savedLlmModels: savedLlmModels ?? this.savedLlmModels,
      activeSavedLlmId: activeSavedLlmId ?? this.activeSavedLlmId,
      globalDefaultLlm: globalDefaultLlm ?? this.globalDefaultLlm,
      globalDefaultLlms: globalDefaultLlms ?? this.globalDefaultLlms,
      walletBalance: walletBalance ?? this.walletBalance,
      llmChannelMode: llmChannelMode ?? this.llmChannelMode,
      officialModelId: officialModelId ?? this.officialModelId,
      twoFactorEnabled: twoFactorEnabled ?? this.twoFactorEnabled,
    );
  }
}

@immutable
class AuthState {
  const AuthState({
    this.user,
    this.isSubmitting = false,
    this.errorMessage,
    this.pending2faToken,
  });

  final TavernUser? user;
  final bool isSubmitting;
  final String? errorMessage;
  final String? pending2faToken;

  bool get isAuthenticated => user != null;
  bool get requires2fa =>
      pending2faToken != null && pending2faToken!.isNotEmpty;

  AuthState copyWith({
    TavernUser? user,
    bool clearUser = false,
    bool? isSubmitting,
    String? errorMessage,
    bool clearError = false,
    String? pending2faToken,
    bool clearPending2fa = false,
  }) {
    return AuthState(
      user: clearUser ? null : (user ?? this.user),
      isSubmitting: isSubmitting ?? this.isSubmitting,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      pending2faToken: clearPending2fa
          ? null
          : (pending2faToken ?? this.pending2faToken),
    );
  }
}

/// 真实云端鉴权控制器（直连 https://tavern.moyubooks.icu + 本地持久化自动续登 + 游客离线体验）
class AuthController extends Notifier<AuthState> {
  static const String _tokenPrefsKey = 'moyu_tavern_jwt_token';

  static const List<String> presetStatuses = [
    '在线 · 墨屿酒馆',
    '执笔推演剧情中',
    '深夜微醺 · 勿扰',
    '潜水翻阅世界书',
  ];

  int _authEpoch = 0;
  Future<void> _tokenWrites = Future.value();

  void _checkEpoch(int epoch) {
    if (epoch != _authEpoch) throw const ApiException('登录会话已变更，请重试');
  }

  @override
  AuthState build() {
    final api = TavernApiClient.instance;
    void expire() => unawaited(logout());
    api.onUnauthorized = expire;
    ref.onDispose(() {
      _authEpoch++;
      if (api.onUnauthorized == expire) api.onUnauthorized = null;
    });
    final epoch = _authEpoch;
    Future.microtask(() => _tryRestoreSavedSession(epoch));
    return const AuthState();
  }

  Future<void> _tryRestoreSavedSession(int epoch) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _checkEpoch(epoch);
      final api = TavernApiClient.instance;
      final savedToken = api.planKind == null
          ? prefs.getString(_tokenPrefsKey)
          : api.accessToken;
      if (savedToken == null || savedToken.isEmpty) return;

      TavernApiClient.instance.configure(accessToken: savedToken);
      final data = await TavernApiClient.instance.getJson('/api/auth/me');
      _checkEpoch(epoch);
      final userJson = data['user'];
      if (userJson is Map<String, dynamic>) {
        final restored = TavernUser.fromJson(userJson);
        state = AuthState(user: restored);
        ref
            .read(uiPreferencesProvider.notifier)
            .applyGenderDefaults(restored.gender, force: false);
        _syncRemoteCatalogs();
      }
    } catch (_) {
      if (epoch == _authEpoch) TavernApiClient.instance.clearToken();
    }
  }

  void _syncRemoteCatalogs() {
    ref.read(characterListProvider.notifier).syncFromServer();
    ref.read(worldbookLibraryProvider.notifier).syncFromServer();
    ref.read(pluginCenterProvider.notifier).syncFromServer();
  }

  // 顺序落盘，确保较早的移除操作不会删掉新登录的令牌。
  Future<void> _writeToken(String? token) {
    return _tokenWrites = _tokenWrites.then((_) async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (token == null) {
          await prefs.remove(_tokenPrefsKey);
        } else {
          await prefs.setString(_tokenPrefsKey, token);
        }
      } catch (_) {}
    });
  }

  Future<void> _persistToken(String token, int epoch) async {
    _checkEpoch(epoch);
    if (token.isEmpty) throw const ApiException('服务器未返回登录凭据');
    TavernApiClient.instance.configure(accessToken: token);
    await _writeToken(token);
    _checkEpoch(epoch);
    ref.read(characterListProvider.notifier).reset();
    ref.read(pluginCenterProvider.notifier).reset();
  }

  Future<bool> login({
    required String email,
    required String password,
  }) async {
    final cleanEmail = email.trim().toLowerCase();
    if (cleanEmail.isEmpty || !cleanEmail.contains('@')) {
      state = state.copyWith(errorMessage: '请输入有效的邮箱地址');
      return false;
    }
    if (password.length < 6) {
      state = state.copyWith(errorMessage: '密码长度至少为 6 位');
      return false;
    }

    final epoch = ++_authEpoch;
    state = state.copyWith(
      isSubmitting: true,
      clearError: true,
      clearPending2fa: true,
    );
    try {
      final res = await TavernApiClient.instance.postJson('/api/auth/login', {
        'email': cleanEmail,
        'password': password,
      });
      _checkEpoch(epoch);
      if (res['requires2fa'] == true) {
        final challenge = (res['twoFactorToken'] ?? '').toString();
        state = state.copyWith(
          isSubmitting: false,
          pending2faToken: challenge,
          clearError: true,
        );
        return false;
      }
      final token = (res['accessToken'] ?? '').toString();
      final userMap = res['user'] as Map<String, dynamic>;
      final loggedUser = TavernUser.fromJson(userMap);
      await _persistToken(token, epoch);
      _checkEpoch(epoch);
      state = AuthState(user: loggedUser);
      ref
          .read(uiPreferencesProvider.notifier)
          .applyGenderDefaults(loggedUser.gender, force: false);
      _checkEpoch(epoch);
      _syncRemoteCatalogs();
      return true;
    } on ApiException catch (e) {
      if (epoch != _authEpoch) return false;
      state = state.copyWith(isSubmitting: false, errorMessage: e.message);
      return false;
    } catch (e) {
      if (epoch != _authEpoch) return false;
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: '无法连接服务器，请检查网络 ($e)',
      );
      return false;
    }
  }

  Future<bool> verifyTwoFactorLogin(String code) async {
    final challenge = state.pending2faToken ?? '';
    if (challenge.isEmpty) {
      state = state.copyWith(errorMessage: '验证会话已失效，请重新登录');
      return false;
    }
    final cleanCode = code.trim();
    if (cleanCode.isEmpty) {
      state = state.copyWith(errorMessage: '请输入 6 位动态验证码或备用恢复码');
      return false;
    }

    final epoch = ++_authEpoch;
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/auth/login/verify-2fa',
        {
          'twoFactorToken': challenge,
          'code': cleanCode,
        },
      );
      final token = (res['accessToken'] ?? '').toString();
      final userMap = res['user'] as Map<String, dynamic>;
      final loggedUser = TavernUser.fromJson(userMap);
      await _persistToken(token, epoch);
      _checkEpoch(epoch);
      state = AuthState(user: loggedUser);
      ref
          .read(uiPreferencesProvider.notifier)
          .applyGenderDefaults(loggedUser.gender, force: false);
      _checkEpoch(epoch);
      _syncRemoteCatalogs();
      return true;
    } on ApiException catch (e) {
      if (epoch != _authEpoch) return false;
      state = state.copyWith(isSubmitting: false, errorMessage: e.message);
      return false;
    } catch (e) {
      if (epoch != _authEpoch) return false;
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: '双重验证失败，请检查网络 ($e)',
      );
      return false;
    }
  }

  void cancelTwoFactorLogin() {
    _authEpoch++;
    state = state.copyWith(isSubmitting: false, clearPending2fa: true, clearError: true);
  }

  Future<String?> updateGender(String gender) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current == null) return '请先登录账号';
    final clean = gender.trim().toLowerCase();
    final normalized = (clean == 'male' || clean == 'female') ? clean : '';

    // 先乐观更新本地状态并立即切换对应主题与 APP 图标
    state = state.copyWith(user: current.copyWith(gender: normalized));
    await ref
        .read(uiPreferencesProvider.notifier)
        .applyGenderDefaults(normalized, force: true);

    if (epoch != _authEpoch) return '登录会话已变更，请重试';
    if (current.isGuest || !TavernApiClient.instance.hasToken) {
      return null;
    }

    try {
      final res = await TavernApiClient.instance.patchJson('/api/auth/me', {
        'gender': normalized,
      });
      _checkEpoch(epoch);
      final userMap = res['user'];
      if (userMap is Map<String, dynamic>) {
        state = state.copyWith(user: TavernUser.fromJson(userMap));
      }
      // 性别切换后立即同步刷新对应板块的世界书库
      ref.read(worldbookLibraryProvider.notifier).syncFromServer();
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (e) {
      return '同步性别偏好失败：$e';
    }
  }

  Future<({Map<String, dynamic>? data, String? error})> setupTwoFactor() async {
    final epoch = _authEpoch;
    try {
      final res = await TavernApiClient.instance.postJson('/api/auth/2fa/setup', {});
      _checkEpoch(epoch);
      return (data: res, error: null);
    } on ApiException catch (e) {
      return (data: null, error: e.message);
    } catch (e) {
      return (data: null, error: '请求失败：$e');
    }
  }

  Future<({List<String>? backupCodes, String? error})> enableTwoFactor(
    String code,
  ) async {
    final epoch = _authEpoch;
    try {
      final res = await TavernApiClient.instance.postJson('/api/auth/2fa/enable', {
        'code': code.trim(),
      });
      _checkEpoch(epoch);
      final userMap = res['user'];
      if (userMap is Map<String, dynamic>) {
        state = state.copyWith(user: TavernUser.fromJson(userMap));
      }
      final rawCodes = res['backupCodes'];
      final codes = rawCodes is List
          ? rawCodes.map((e) => e.toString()).toList()
          : const <String>[];
      return (backupCodes: codes, error: null);
    } on ApiException catch (e) {
      return (backupCodes: null, error: e.message);
    } catch (e) {
      return (backupCodes: null, error: '开启 2FA 失败：$e');
    }
  }

  Future<String?> disableTwoFactor({
    required String password,
    required String code,
  }) async {
    final epoch = _authEpoch;
    try {
      final res = await TavernApiClient.instance.postJson('/api/auth/2fa/disable', {
        'password': password,
        'code': code.trim(),
      });
      _checkEpoch(epoch);
      final userMap = res['user'];
      if (userMap is Map<String, dynamic>) {
        state = state.copyWith(user: TavernUser.fromJson(userMap));
      }
      // 性别切换后立即同步刷新对应板块的世界书库
      ref.read(worldbookLibraryProvider.notifier).syncFromServer();
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (e) {
      return '关闭 2FA 失败：$e';
    }
  }

  Future<({List<String>? backupCodes, String? error})>
      regenerateTwoFactorBackupCodes(String code) async {
    final epoch = _authEpoch;
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/auth/2fa/regenerate-backup-codes',
        {'code': code.trim()},
      );
      _checkEpoch(epoch);
      final rawCodes = res['backupCodes'];
      final codes = rawCodes is List
          ? rawCodes.map((e) => e.toString()).toList()
          : const <String>[];
      return (backupCodes: codes, error: null);
    } on ApiException catch (e) {
      return (backupCodes: null, error: e.message);
    } catch (e) {
      return (backupCodes: null, error: '重新生成恢复码失败：$e');
    }
  }

  Future<bool> register({
    required String nickname,
    required String email,
    required String password,
    required String confirmPassword,
    String gender = '',
  }) async {
    final cleanName = nickname.trim();
    final cleanEmail = email.trim().toLowerCase();
    final cleanGender = gender.trim().toLowerCase();

    if (cleanName.isEmpty) {
      state = state.copyWith(errorMessage: '请填写你的酒馆昵称（将作为 {{user}} 称呼）');
      return false;
    }
    if (cleanEmail.isEmpty || !cleanEmail.contains('@')) {
      state = state.copyWith(errorMessage: '请输入有效的邮箱地址');
      return false;
    }
    if (password.length < 6) {
      state = state.copyWith(errorMessage: '密码长度至少为 6 位');
      return false;
    }
    if (password != confirmPassword) {
      state = state.copyWith(errorMessage: '两次输入的密码不一致');
      return false;
    }

    final epoch = ++_authEpoch;
    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      final res = await TavernApiClient.instance.postJson('/api/auth/register', {
        'nickname': cleanName,
        'email': cleanEmail,
        'password': password,
        'gender': cleanGender,
      });
      _checkEpoch(epoch);
      final token = (res['accessToken'] ?? '').toString();
      final userMap = res['user'] as Map<String, dynamic>;
      final newUser = TavernUser.fromJson(userMap);
      await _persistToken(token, epoch);
      _checkEpoch(epoch);
      state = AuthState(user: newUser);
      await ref
          .read(uiPreferencesProvider.notifier)
          .applyGenderDefaults(newUser.gender, force: true);
      _checkEpoch(epoch);
      _syncRemoteCatalogs();
      return true;
    } on ApiException catch (e) {
      if (epoch != _authEpoch) return false;
      state = state.copyWith(isSubmitting: false, errorMessage: e.message);
      return false;
    } catch (e) {
      if (epoch != _authEpoch) return false;
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: '连接服务器失败，请稍后重试 ($e)',
      );
      return false;
    }
  }

  void enterAsGuest() {
    unawaited(logout());
    state = const AuthState(
      user: TavernUser(
        id: 'u_guest',
        nickname: '旅人',
        email: 'guest@moyubooks.icu',
        userPersona: '暂未署名借宿的过路旅人。',
        isGuest: true,
      ),
    );
  }

  Future<void> updatePersona({
    required String nickname,
    required String userPersona,
    String? avatarUrl,
  }) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current == null) return;
    final cleanAvatar = avatarUrl?.trim() ?? '';

    if (!current.isGuest && TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.patchJson('/api/auth/me', {
          'nickname': nickname.trim(),
          'userPersona': userPersona.trim(),
          'avatarUrl': cleanAvatar,
        });
        _checkEpoch(epoch);
        if (res['user'] is Map<String, dynamic>) {
          state = state.copyWith(user: TavernUser.fromJson(res['user']));
          return;
        }
      } catch (_) {}
    }

    if (epoch != _authEpoch) return;
    state = state.copyWith(
      user: current.copyWith(
        nickname: nickname.trim().isEmpty ? current.nickname : nickname.trim(),
        userPersona: userPersona.trim(),
        avatarUrl: cleanAvatar.isEmpty
            ? TavernPortraitImage.defaultUserAvatar
            : cleanAvatar,
      ),
    );
  }

  Future<void> cycleOnlineStatus() async {
    final current = state.user;
    if (current == null) return;
    final idx = presetStatuses.indexOf(current.statusText);
    final next = presetStatuses[(idx + 1) % presetStatuses.length];
    state = state.copyWith(user: current.copyWith(statusText: next));

    if (!current.isGuest && TavernApiClient.instance.hasToken) {
      try {
        await TavernApiClient.instance.patchJson('/api/auth/me', {
          'statusText': next,
        });
      } catch (_) {}
    }
  }

  Future<String?> changePassword({
    required String oldPassword,
    required String newPassword,
    required String confirmPassword,
  }) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current == null) return '当前尚未登录';
    if (newPassword.length < 6) return '新密码长度不能少于 6 位';
    if (newPassword != confirmPassword) return '两次输入的新密码不一致';

    if (current.isGuest) {
      return '当前为游客离线体验模式，请先注册正式账号';
    }

    try {
      await TavernApiClient.instance.postJson('/api/auth/change-password', {
        'oldPassword': oldPassword,
        'newPassword': newPassword,
      });
      _checkEpoch(epoch);
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (e) {
      return '网络请求失败：$e';
    }
  }

  /// 根据输入的（或已保存的）URL 和 Key 查询可用模型列表
  Future<({List<LlmModelOption> models, String? baseUrl, String? error})>
      fetchAvailableLlmModels({
    String baseUrl = '',
    String apiKey = '',
  }) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current == null || current.isGuest) {
      return (
        models: const <LlmModelOption>[],
        baseUrl: null,
        error: '请先登录正式账号后再查询云端模型列表',
      );
    }
    try {
      final res =
          await TavernApiClient.instance.postJson('/api/auth/llm-models', {
        'baseUrl': baseUrl.trim(),
        'apiKey': apiKey.trim(),
      });
      _checkEpoch(epoch);
      final rawList = res['models'];
      final options = <LlmModelOption>[];
      if (rawList is List) {
        for (final item in rawList.whereType<Map<String, dynamic>>()) {
          final id = (item['id'] ?? '').toString().trim();
          if (id.isEmpty) continue;
          options.add(
            LlmModelOption(
              id: id,
              contextTokens:
                  (item['contextTokens'] as num?)?.toInt() ?? 131072,
            ),
          );
        }
      }
      if (baseUrl.trim().isEmpty && apiKey.trim().isEmpty && options.isNotEmpty) {
        state = state.copyWith(
          user: current.copyWith(
            availableLlmModels: options.map((e) => e.id).toList(),
          ),
        );
      }
      return (
        models: options,
        baseUrl: res['baseUrl']?.toString(),
        error: null,
      );
    } on ApiException catch (e) {
      return (models: const <LlmModelOption>[], baseUrl: null, error: e.message);
    } catch (e) {
      return (
        models: const <LlmModelOption>[],
        baseUrl: null,
        error: '查询失败：$e',
      );
    }
  }

  Future<String?> saveCustomLlmConfig({
    String? baseUrl,
    String? apiKey,
    String? model,
    List<String>? availableModels,
    bool clearApiKey = false,
  }) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current == null || current.isGuest) {
      return '请先登录正式账号后再保存云端模型配置';
    }
    try {
      final payload = <String, dynamic>{
        if (baseUrl != null) 'baseUrl': baseUrl.trim(),
        if (apiKey != null && apiKey.trim().isNotEmpty) 'apiKey': apiKey.trim(),
        if (model != null) 'model': model.trim(),
        if (availableModels != null) 'availableModels': availableModels,
        if (clearApiKey) 'clearApiKey': true,
      };
      final res = await TavernApiClient.instance
          .patchJson('/api/auth/llm-config', payload);
      _checkEpoch(epoch);
      if (res['user'] is Map<String, dynamic>) {
        state = state.copyWith(user: TavernUser.fromJson(res['user']));
      }
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (e) {
      return '保存失败：$e';
    }
  }

  /// 仅切换当前激活的自定义模型（保留已保存的 Base URL 与 API Key，并切回 custom 通道）
  Future<String?> switchActiveModel(String modelId) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current != null) {
      for (final item in current.enabledSavedLlmModels) {
        if (item.model == modelId.trim()) {
          return updateSavedLlmModel(item.id, activate: true);
        }
      }
    }
    final err = await saveCustomLlmConfig(model: modelId);
    if (epoch != _authEpoch) return '登录会话已变更，请重试';
    if (err != null) return err;
    return selectLlmChannel(channelMode: 'custom');
  }

  static String _maskKeyLocal(String raw) {
    final k = raw.trim();
    if (k.length >= 10) return '${k.substring(0, 4)}…${k.substring(k.length - 4)}';
    return k.isEmpty ? '' : '已配置';
  }

  static const String globalDefaultLlmId = '__global_default__';

  TavernUser _reconcileLocalSavedLlm(
    TavernUser current,
    List<SavedLlmModelItem> nextList, {
    String? preferredActiveId,
    bool forceCustomChannel = false,
  }) {
    final enabledList = nextList.where((m) => m.enabled).toList();
    final targetId = preferredActiveId ??
        (current.globalDefaultLlm.isActive
            ? globalDefaultLlmId
            : current.activeSavedLlmId);

    if (targetId == globalDefaultLlmId) {
      final normalized =
          nextList.map((m) => m.copyWith(isActive: false)).toList();
      return current.copyWith(
        savedLlmModels: normalized,
        activeSavedLlmId: '',
        hasCustomLlm: false,
        customLlmBaseUrl: '',
        customLlmModel: '',
        availableLlmModels: enabledList.map((e) => e.model).toSet().toList(),
        globalDefaultLlm: current.globalDefaultLlm.copyWith(isActive: true),
        llmChannelMode: forceCustomChannel ? 'custom' : current.llmChannelMode,
      );
    }

    SavedLlmModelItem? active;
    for (final m in enabledList) {
      if (m.id == targetId) {
        active = m;
        break;
      }
    }
    active ??= enabledList.isNotEmpty ? enabledList.first : null;
    final normalized = nextList
        .map(
          (m) => m.copyWith(
            isActive: active != null && m.enabled && m.id == active.id,
          ),
        )
        .toList();
    final nextChannel = forceCustomChannel && active != null
        ? 'custom'
        : current.llmChannelMode;
    return current.copyWith(
      savedLlmModels: normalized,
      activeSavedLlmId: active?.id ?? '',
      hasCustomLlm: active != null && active.hasApiKey,
      customLlmBaseUrl: active?.baseUrl ?? '',
      customLlmModel: active?.model ?? '',
      availableLlmModels: enabledList.map((e) => e.model).toSet().toList(),
      globalDefaultLlm: current.globalDefaultLlm.copyWith(
        isActive: nextChannel != 'official' && active == null,
      ),
      llmChannelMode: nextChannel,
    );
  }

  /// 一键切换为站长全局保存的兜底对话大模型（支持指定站长展示的全局多模型之一）
  Future<String?> useGlobalDefaultLlm({String? modelName}) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current == null) return '当前尚未登录';
    final cleanModel = (modelName ?? '').trim();

    if (!current.isGuest && TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/auth/llm-models/use-global',
          {if (cleanModel.isNotEmpty) 'model': cleanModel},
        );
        _checkEpoch(epoch);
        if (res['user'] is Map<String, dynamic>) {
          state = state.copyWith(user: TavernUser.fromJson(res['user']));
        }
        return null;
      } on ApiException catch (e) {
        return e.message;
      } catch (e) {
        return '切换全局兜底模型失败：$e';
      }
    }

    final targetModel = cleanModel.isNotEmpty
        ? cleanModel
        : current.globalDefaultLlm.model;
    final updatedGlobals = current.effectiveGlobalDefaultLlms
        .map((g) => g.copyWith(isActive: g.model == targetModel))
        .toList();
    final updatedUser = _reconcileLocalSavedLlm(
      current,
      current.savedLlmModels,
      preferredActiveId: globalDefaultLlmId,
      forceCustomChannel: true,
    );
    state = state.copyWith(
      user: updatedUser.copyWith(
        globalDefaultLlm: updatedUser.globalDefaultLlm.copyWith(
          model: targetModel,
          isActive: true,
        ),
        globalDefaultLlms: updatedGlobals,
      ),
    );
    return null;
  }

  /// 批量勾选保存 1~N 个喜欢的对话大模型（默认全部启用，支持多 Key 混存）
  Future<({int addedCount, int updatedCount, String? error})>
      batchSaveLlmModels({
    required String baseUrl,
    required String apiKey,
    required List<LlmModelOption> models,
    bool activateFirst = true,
  }) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current == null) {
      return (addedCount: 0, updatedCount: 0, error: '当前尚未登录');
    }
    if (models.isEmpty) {
      return (addedCount: 0, updatedCount: 0, error: '请先勾选至少 1 个模型');
    }

    final cleanUrl = baseUrl.trim().replaceAll(RegExp(r'/+$'), '');
    final cleanKey = apiKey.trim();

    if (!current.isGuest && TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/auth/llm-models/batch',
          {
            'baseUrl': cleanUrl,
            'apiKey': cleanKey,
            'models': models
                .map(
                  (m) => {
                    'id': m.id.trim(),
                    'label': m.id.trim(),
                    'contextTokens': m.contextTokens,
                  },
                )
                .toList(),
            'activateFirst': activateFirst,
          },
        );
        _checkEpoch(epoch);
        if (res['user'] is Map<String, dynamic>) {
          state = state.copyWith(user: TavernUser.fromJson(res['user']));
        }
        return (
          addedCount: (res['addedCount'] as num?)?.toInt() ?? 0,
          updatedCount: (res['updatedCount'] as num?)?.toInt() ?? 0,
          error: null,
        );
      } on ApiException catch (e) {
        return (addedCount: 0, updatedCount: 0, error: e.message);
      } catch (e) {
        return (addedCount: 0, updatedCount: 0, error: '批量保存失败：$e');
      }
    }

    // 游客/本地预览模式：直接更新内存列表方便无网体验与测试
    if (cleanUrl.isEmpty) {
      return (addedCount: 0, updatedCount: 0, error: '请先填写接口地址 (Base URL)');
    }
    final nextList = [...current.savedLlmModels];
    var added = 0;
    var updated = 0;
    String? firstId;
    for (var i = 0; i < models.length; i++) {
      final m = models[i];
      final mid = m.id.trim();
      if (mid.isEmpty) continue;
      final existIdx = nextList.indexWhere(
        (x) =>
            x.baseUrl.toLowerCase() == cleanUrl.toLowerCase() && x.model == mid,
      );
      if (existIdx >= 0) {
        final old = nextList[existIdx];
        final merged = old.copyWith(
          enabled: true,
          contextTokens: m.contextTokens,
          hasApiKey: cleanKey.isNotEmpty || old.hasApiKey,
          apiKeyMasked: cleanKey.isNotEmpty
              ? _maskKeyLocal(cleanKey)
              : old.apiKeyMasked,
        );
        nextList[existIdx] = merged;
        firstId ??= merged.id;
        updated++;
      } else {
        final newId =
            'ul_local_${DateTime.now().microsecondsSinceEpoch}_$i';
        nextList.add(
          SavedLlmModelItem(
            id: newId,
            label: mid,
            model: mid,
            baseUrl: cleanUrl,
            apiKeyMasked: _maskKeyLocal(cleanKey),
            hasApiKey: cleanKey.isNotEmpty,
            contextTokens: m.contextTokens,
            enabled: true,
          ),
        );
        firstId ??= newId;
        added++;
      }
    }
    state = state.copyWith(
      user: _reconcileLocalSavedLlm(
        current,
        nextList,
        preferredActiveId: activateFirst ? firstId : null,
        forceCustomChannel: activateFirst,
      ),
    );
    return (addedCount: added, updatedCount: updated, error: null);
  }

  /// 更新单条已保存的对话大模型（单独启用/关闭、设为当前使用或修改备注名）
  Future<String?> updateSavedLlmModel(
    String itemId, {
    bool? enabled,
    bool? activate,
    String? label,
  }) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current == null) return '当前尚未登录';

    if (!current.isGuest && TavernApiClient.instance.hasToken) {
      try {
        final payload = <String, dynamic>{
          if (enabled != null) 'enabled': enabled,
          if (activate != null) 'activate': activate,
          if (label != null) 'label': label.trim(),
        };
        final res = await TavernApiClient.instance
            .patchJson('/api/auth/llm-models/$itemId', payload);
        _checkEpoch(epoch);
        if (res['user'] is Map<String, dynamic>) {
          state = state.copyWith(user: TavernUser.fromJson(res['user']));
        }
        return null;
      } on ApiException catch (e) {
        return e.message;
      } catch (e) {
        return '更新模型状态失败：$e';
      }
    }

    final idx = current.savedLlmModels.indexWhere((x) => x.id == itemId);
    if (idx < 0) return '未找到对应的已保存模型';
    final nextList = [...current.savedLlmModels];
    var target = nextList[idx];
    if (label != null && label.trim().isNotEmpty) {
      target = target.copyWith(label: label.trim());
    }
    if (enabled != null) {
      target = target.copyWith(enabled: enabled);
    }
    if (activate == true) {
      target = target.copyWith(enabled: true);
    }
    nextList[idx] = target;
    state = state.copyWith(
      user: _reconcileLocalSavedLlm(
        current,
        nextList,
        preferredActiveId: activate == true
            ? itemId
            : (enabled == false && current.activeSavedLlmId == itemId
                ? ''
                : current.activeSavedLlmId),
        forceCustomChannel: activate == true,
      ),
    );
    return null;
  }

  /// 删除单条已保存的对话大模型
  Future<String?> deleteSavedLlmModel(String itemId) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current == null) return '当前尚未登录';

    if (!current.isGuest && TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance
            .deleteJson('/api/auth/llm-models/$itemId');
        _checkEpoch(epoch);
        if (res['user'] is Map<String, dynamic>) {
          state = state.copyWith(user: TavernUser.fromJson(res['user']));
        }
        return null;
      } on ApiException catch (e) {
        return e.message;
      } catch (e) {
        return '删除模型失败：$e';
      }
    }

    final nextList =
        current.savedLlmModels.where((x) => x.id != itemId).toList();
    state = state.copyWith(
      user: _reconcileLocalSavedLlm(
        current,
        nextList,
        preferredActiveId:
            current.activeSavedLlmId == itemId ? '' : current.activeSavedLlmId,
      ),
    );
    return null;
  }

  /// 切换官方自带模型通道 / 自定义 API 通道
  Future<String?> selectLlmChannel({
    required String channelMode,
    String? officialModelId,
  }) async {
    final epoch = _authEpoch;
    final current = state.user;
    if (current == null || current.isGuest) {
      return '请先登录正式账号后再切换云端模型通道';
    }
    try {
      final res =
          await TavernApiClient.instance.postJson('/api/wallet/select-channel', {
        'channelMode': channelMode,
        if (officialModelId != null && officialModelId.isNotEmpty)
          'officialModelId': officialModelId,
      });
      _checkEpoch(epoch);
      if (res['user'] is Map<String, dynamic>) {
        state = state.copyWith(user: TavernUser.fromJson(res['user']));
      }
      return null;
    } on ApiException catch (e) {
      return e.message;
    } catch (e) {
      return '切换通道失败：$e';
    }
  }

  Future<void> refreshProfile() async {
    final epoch = _authEpoch;
    if (!TavernApiClient.instance.hasToken) return;
    try {
      final data = await TavernApiClient.instance.getJson('/api/auth/me');
      if (epoch != _authEpoch) return;
      if (data['user'] is Map<String, dynamic>) {
        state = state.copyWith(user: TavernUser.fromJson(data['user']));
      }
    } catch (_) {}
  }

  void clearError() {
    if (state.errorMessage != null) {
      state = state.copyWith(clearError: true);
    }
  }

  @visibleForTesting
  void setUserForTest(TavernUser user) {
    _authEpoch++;
    state = state.copyWith(user: user);
  }

  Future<void> logout() {
    _authEpoch++;
    TavernApiClient.instance.clearToken();
    final removed = _writeToken(null);
    LocalSubscriptionManager.instance.disconnect();
    unawaited(ChatInputBar.clearAllDrafts());
    state = const AuthState();
    ref.read(characterListProvider.notifier).reset();
    ref.read(pluginCenterProvider.notifier).reset();
    return removed;
  }
}

final authControllerProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);
