import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../worldbook/presentation/worldbook_controller.dart';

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
    this.isGuest = false,
    this.isAdmin = false,
    this.hasCustomLlm = false,
    this.customLlmBaseUrl = '',
    this.customLlmModel = '',
  });

  final String id;
  final String nickname;
  final String email;
  final String userPersona;
  final String avatarUrl;
  final String statusText;
  final bool isGuest;
  final bool isAdmin;
  final bool hasCustomLlm;
  final String customLlmBaseUrl;
  final String customLlmModel;

  factory TavernUser.fromJson(Map<String, dynamic> json) {
    final rawAvatar = (json['avatarUrl'] ?? '').toString().trim();
    return TavernUser(
      id: (json['id'] ?? '').toString(),
      nickname: (json['nickname'] ?? '旅人').toString(),
      email: (json['email'] ?? '').toString(),
      userPersona: (json['userPersona'] ?? '').toString(),
      avatarUrl: rawAvatar.isEmpty
          ? TavernPortraitImage.defaultUserAvatar
          : rawAvatar,
      statusText: (json['statusText'] ?? '在线 · 墨屿酒馆').toString(),
      isAdmin: json['isAdmin'] == true,
      hasCustomLlm: json['hasCustomLlm'] == true,
      customLlmBaseUrl: (json['customLlmBaseUrl'] ?? '').toString(),
      customLlmModel: (json['customLlmModel'] ?? '').toString(),
    );
  }

  TavernUser copyWith({
    String? nickname,
    String? email,
    String? userPersona,
    String? avatarUrl,
    String? statusText,
    bool? isGuest,
    bool? hasCustomLlm,
    String? customLlmBaseUrl,
    String? customLlmModel,
  }) {
    return TavernUser(
      id: id,
      nickname: nickname ?? this.nickname,
      email: email ?? this.email,
      userPersona: userPersona ?? this.userPersona,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      statusText: statusText ?? this.statusText,
      isGuest: isGuest ?? this.isGuest,
      isAdmin: isAdmin,
      hasCustomLlm: hasCustomLlm ?? this.hasCustomLlm,
      customLlmBaseUrl: customLlmBaseUrl ?? this.customLlmBaseUrl,
      customLlmModel: customLlmModel ?? this.customLlmModel,
    );
  }
}

@immutable
class AuthState {
  const AuthState({
    this.user,
    this.isSubmitting = false,
    this.errorMessage,
  });

  final TavernUser? user;
  final bool isSubmitting;
  final String? errorMessage;

  bool get isAuthenticated => user != null;

  AuthState copyWith({
    TavernUser? user,
    bool clearUser = false,
    bool? isSubmitting,
    String? errorMessage,
    bool clearError = false,
  }) {
    return AuthState(
      user: clearUser ? null : (user ?? this.user),
      isSubmitting: isSubmitting ?? this.isSubmitting,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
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
        state = AuthState(user: TavernUser.fromJson(userJson));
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

    state = state.copyWith(isSubmitting: true, clearError: true);
    try {
      final res = await TavernApiClient.instance.postJson('/api/auth/login', {
        'email': cleanEmail,
        'password': password,
      });
      final token = (res['accessToken'] ?? '').toString();
      final userMap = res['user'] as Map<String, dynamic>;
      await _persistToken(token);
      state = AuthState(user: TavernUser.fromJson(userMap));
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

  Future<bool> register({
    required String nickname,
    required String email,
    required String password,
    required String confirmPassword,
  }) async {
    final cleanName = nickname.trim();
    final cleanEmail = email.trim().toLowerCase();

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
      });
      final token = (res['accessToken'] ?? '').toString();
      final userMap = res['user'] as Map<String, dynamic>;
      await _persistToken(token);
      state = AuthState(user: TavernUser.fromJson(userMap));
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

  Future<String?> saveCustomLlmConfig({
    required String baseUrl,
    required String apiKey,
    required String model,
  }) async {
    final current = state.user;
    if (current == null || current.isGuest) {
      return '请先登录正式账号后再保存云端模型配置';
    }
    try {
      final res =
          await TavernApiClient.instance.patchJson('/api/auth/llm-config', {
        'baseUrl': baseUrl.trim(),
        'apiKey': apiKey.trim(),
        'model': model.trim(),
      });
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
