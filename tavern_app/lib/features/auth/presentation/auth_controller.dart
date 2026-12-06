import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 当前登录用户与玩家人设（{{user}}）信息
@immutable
class TavernUser {
  const TavernUser({
    required this.id,
    required this.nickname,
    required this.email,
    required this.userPersona,
    this.isGuest = false,
  });

  final String id;
  final String nickname; // 默认作为 {{user}} 名称
  final String email;
  final String userPersona; // 玩家在酒馆中的默认身份简介
  final bool isGuest;

  TavernUser copyWith({
    String? nickname,
    String? email,
    String? userPersona,
  }) {
    return TavernUser(
      id: id,
      nickname: nickname ?? this.nickname,
      email: email ?? this.email,
      userPersona: userPersona ?? this.userPersona,
      isGuest: isGuest,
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

/// 认证状态控制器（Phase 1 直接对接 FastAPI /auth/login 与 /auth/register JWT）
class AuthController extends Notifier<AuthState> {
  final Map<String, ({String password, TavernUser user})> _mockUsers = {
    'demo@moyubooks.icu': (
      password: 'password123',
      user: const TavernUser(
        id: 'u_demo',
        nickname: '夜行旅人',
        email: 'demo@moyubooks.icu',
        userPersona: '偶然推开酒馆木门的异乡旅人，擅长倾听旧事。',
      ),
    ),
  };

  @override
  AuthState build() => const AuthState();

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
    await Future<void>.delayed(const Duration(milliseconds: 350));

    final record = _mockUsers[cleanEmail];
    if (record != null && record.password != password) {
      state = state.copyWith(
        isSubmitting: false,
        errorMessage: '账号或密码不正确',
      );
      return false;
    }

    final loggedInUser = record?.user ??
        TavernUser(
          id: 'u_${DateTime.now().millisecondsSinceEpoch}',
          nickname: cleanEmail.split('@').first,
          email: cleanEmail,
          userPersona: '推门而入的神秘访客。',
        );

    _mockUsers[cleanEmail] = (password: password, user: loggedInUser);
    state = AuthState(user: loggedInUser);
    return true;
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
    if (_mockUsers.containsKey(cleanEmail)) {
      state = state.copyWith(errorMessage: '该邮箱已注册，请直接切换至登录');
      return false;
    }

    state = state.copyWith(isSubmitting: true, clearError: true);
    await Future<void>.delayed(const Duration(milliseconds: 400));

    final newUser = TavernUser(
      id: 'u_${DateTime.now().millisecondsSinceEpoch}',
      nickname: cleanName,
      email: cleanEmail,
      userPersona: '初来乍到的旅人，以「$cleanName」之名游历各处酒馆。',
    );
    _mockUsers[cleanEmail] = (password: password, user: newUser);
    state = AuthState(user: newUser);
    return true;
  }

  void enterAsGuest() {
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

  void updatePersona({
    required String nickname,
    required String userPersona,
  }) {
    final current = state.user;
    if (current == null) return;
    final updated = current.copyWith(
      nickname: nickname.trim().isEmpty ? current.nickname : nickname.trim(),
      userPersona: userPersona.trim(),
    );
    state = state.copyWith(user: updated);
  }

  void clearError() {
    if (state.errorMessage != null) {
      state = state.copyWith(clearError: true);
    }
  }

  void logout() {
    state = const AuthState();
  }
}

final authControllerProvider = NotifierProvider<AuthController, AuthState>(
  AuthController.new,
);
