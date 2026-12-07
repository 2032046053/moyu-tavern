import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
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

  String get contextBadge {
    if (contextTokens >= 1000000) {
      final m = contextTokens / 1048576.0;
      return (m - m.round()).abs() < 0.08
          ? '${m.round()}M'
          : '${m.toStringAsFixed(1)}M';
    }
    if (contextTokens == 200000) return '200K';
    if (contextTokens >= 10000) {
      final k = contextTokens / 1024.0;
      if ((k - k.round()).abs() < 0.5) return '${k.round()}K';
      return '${(contextTokens / 1000.0).round()}K';
    }
    return '${(contextTokens / 1000.0).toStringAsFixed(0)}K';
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
  final double walletBalance;
  final String llmChannelMode;
  final String officialModelId;
  final bool twoFactorEnabled;

  factory TavernUser.fromJson(Map<String, dynamic> json) {
    final rawAvatar = (json['avatarUrl'] ?? '').toString().trim();
    final rawModels = json['availableLlmModels'];
    final parsedModels = rawModels is List
        ? rawModels
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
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
      hasCustomLlm: json['hasCustomLlm'] == true,
      customLlmBaseUrl: (json['customLlmBaseUrl'] ?? '').toString(),
      customLlmModel: (json['customLlmModel'] ?? '').toString(),
      availableLlmModels: parsedModels,
      walletBalance: (json['walletBalance'] as num?)?.toDouble() ?? 0.0,
      llmChannelMode: (json['llmChannelMode'] ?? 'custom').toString(),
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

  @override
  AuthState build() {
    Future.microtask(_tryRestoreSavedSession);
    return const AuthState();
  }

  Future<void> _tryRestoreSavedSession() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedToken = prefs.getString(_tokenPrefsKey);
      if (savedToken == null || savedToken.isEmpty) return;

      TavernApiClient.instance.configure(accessToken: savedToken);
      final data = await TavernApiClient.instance.getJson('/api/auth/me');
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
      TavernApiClient.instance.clearToken();
    }
  }

  void _syncRemoteCatalogs() {
    ref.read(characterListProvider.notifier).syncFromServer();
    ref.read(worldbookLibraryProvider.notifier).syncFromServer();
  }

  Future<void> _persistToken(String token) async {
    TavernApiClient.instance.configure(accessToken: token);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_tokenPrefsKey, token);
    } catch (_) {}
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
      await _persistToken(token);
      state = AuthState(user: loggedUser);
      ref
          .read(uiPreferencesProvider.notifier)
          .applyGenderDefaults(loggedUser.gender, force: false);
      _syncRemoteCatalogs();
      return true;
    } on ApiException catch (e) {
      state = state.copyWith(isSubmitting: false, errorMessage: e.message);
      return false;
    } catch (e) {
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
      await _persistToken(token);
      state = AuthState(user: loggedUser);
      ref
          .read(uiPreferencesProvider.notifier)
          .applyGenderDefaults(loggedUser.gender, force: false);
      _syncRemoteCatalogs();
      return true;
    } on ApiException catch (e) {
      state = state.copyWith(isSubmitting: false, errorMessage: e.message);
      return false;
    } catch (e) {
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: '双重验证失败，请检查网络 ($e)',
      );
      return false;
    }
  }

  void cancelTwoFactorLogin() {
    state = state.copyWith(clearPending2fa: true, clearError: true);
  }

  Future<String?> updateGender(String gender) async {
    final current = state.user;
    if (current == null) return '请先登录账号';
    final clean = gender.trim().toLowerCase();
    final normalized = (clean == 'male' || clean == 'female') ? clean : '';

    // 先乐观更新本地状态并立即切换对应主题与 APP 图标
    state = state.copyWith(user: current.copyWith(gender: normalized));
    await ref
        .read(uiPreferencesProvider.notifier)
        .applyGenderDefaults(normalized, force: true);

    if (current.isGuest || !TavernApiClient.instance.hasToken) {
      return null;
    }

    try {
      final res = await TavernApiClient.instance.patchJson('/api/auth/me', {
        'gender': normalized,
      });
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
    try {
      final res = await TavernApiClient.instance.postJson('/api/auth/2fa/setup', {});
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
    try {
      final res = await TavernApiClient.instance.postJson('/api/auth/2fa/enable', {
        'code': code.trim(),
      });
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
    try {
      final res = await TavernApiClient.instance.postJson('/api/auth/2fa/disable', {
        'password': password,
        'code': code.trim(),
      });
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
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/auth/2fa/regenerate-backup-codes',
        {'code': code.trim()},
      );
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

    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      final res = await TavernApiClient.instance.postJson('/api/auth/register', {
        'nickname': cleanName,
        'email': cleanEmail,
        'password': password,
        'gender': cleanGender,
      });
      final token = (res['accessToken'] ?? '').toString();
      final userMap = res['user'] as Map<String, dynamic>;
      final newUser = TavernUser.fromJson(userMap);
      await _persistToken(token);
      state = AuthState(user: newUser);
      await ref
          .read(uiPreferencesProvider.notifier)
          .applyGenderDefaults(newUser.gender, force: true);
      _syncRemoteCatalogs();
      return true;
    } on ApiException catch (e) {
      state = state.copyWith(isSubmitting: false, errorMessage: e.message);
      return false;
    } catch (e) {
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: '连接服务器失败，请稍后重试 ($e)',
      );
      return false;
    }
  }

  void enterAsGuest() {
    TavernApiClient.instance.clearToken();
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
        if (res['user'] is Map<String, dynamic>) {
          state = state.copyWith(user: TavernUser.fromJson(res['user']));
          return;
        }
      } catch (_) {}
    }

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
    final err = await saveCustomLlmConfig(model: modelId);
    if (err != null) return err;
    return selectLlmChannel(channelMode: 'custom');
  }

  /// 切换官方自带模型通道 / 自定义 API 通道
  Future<String?> selectLlmChannel({
    required String channelMode,
    String? officialModelId,
  }) async {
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
    if (!TavernApiClient.instance.hasToken) return;
    try {
      final data = await TavernApiClient.instance.getJson('/api/auth/me');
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

  Future<void> logout() async {
    TavernApiClient.instance.clearToken();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_tokenPrefsKey);
    } catch (_) {}
    state = const AuthState();
  }
}

final authControllerProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);
