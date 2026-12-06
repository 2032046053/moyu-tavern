import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';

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
  });

  final String id;
  final String nickname; // 默认作为 {{user}} 名称
  final String email;
  final String userPersona; // 玩家在酒馆中的默认身份签名
  final String avatarUrl; // 支持内置二次元头像或自定义网络头像 URL
  final String statusText; // 类似 QQ 的在线状态签名
  final bool isGuest;

  TavernUser copyWith({
    String? nickname,
    String? email,
    String? userPersona,
    String? avatarUrl,
    String? statusText,
    bool? isGuest,
  }) {
    return TavernUser(
      id: id,
      nickname: nickname ?? this.nickname,
      email: email ?? this.email,
      userPersona: userPersona ?? this.userPersona,
      avatarUrl: avatarUrl ?? this.avatarUrl,
      statusText: statusText ?? this.statusText,
      isGuest: isGuest ?? this.isGuest,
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

/// 认证状态控制器（支持登录、注册、游客、修改人设/头像/在线状态、修改密码）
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

  static const List<String> presetStatuses = [
    '在线 · 墨屿酒馆',
    '执笔推演剧情中',
    '深夜微醺 · 勿扰',
    '潜水翻阅世界书',
  ];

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
    await Future<void>.delayed(const Duration(milliseconds: 300));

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
    await Future<void>.delayed(const Duration(milliseconds: 350));

    final newUser = TavernUser(
      id: 'u_${DateTime.now().millisecondsSinceEpoch}',
      nickname: cleanName,
      email: cleanEmail,
      userPersona: '以「$cleanName」之名游历各处酒馆的旅人。',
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
    String? avatarUrl,
  }) {
    final current = state.user;
    if (current == null) return;
    final cleanAvatar = avatarUrl?.trim() ?? '';
    final updated = current.copyWith(
      nickname: nickname.trim().isEmpty ? current.nickname : nickname.trim(),
      userPersona: userPersona.trim(),
      avatarUrl: cleanAvatar.isEmpty
          ? TavernPortraitImage.defaultUserAvatar
          : cleanAvatar,
    );
    final existing = _mockUsers[current.email];
    if (existing != null) {
      _mockUsers[current.email] = (password: existing.password, user: updated);
    }
    state = state.copyWith(user: updated);
  }

  void cycleOnlineStatus() {
    final current = state.user;
    if (current == null) return;
    final idx = presetStatuses.indexOf(current.statusText);
    final next = presetStatuses[(idx + 1) % presetStatuses.length];
    state = state.copyWith(user: current.copyWith(statusText: next));
  }

  /// 修改当前账号密码（成功返回 null，失败返回错误文案）
  String? changePassword({
    required String oldPassword,
    required String newPassword,
    required String confirmPassword,
  }) {
    final current = state.user;
    if (current == null) return '当前尚未登录';

    if (newPassword.length < 6) {
      return '新密码长度不能少于 6 位';
    }
    if (newPassword != confirmPassword) {
      return '两次输入的新密码不一致';
    }

    if (current.isGuest) {
      // 游客直接设置密码转为正式本地会话密码
      final upgraded = current.copyWith(isGuest: false);
      _mockUsers[current.email] = (password: newPassword, user: upgraded);
      state = state.copyWith(user: upgraded);
      return null;
    }

    final record = _mockUsers[current.email];
    if (record != null && record.password != oldPassword) {
      return '原密码输入不正确';
    }

    _mockUsers[current.email] = (password: newPassword, user: current);
    return null;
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
