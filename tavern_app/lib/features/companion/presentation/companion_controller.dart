import 'dart:async';
import 'dart:convert';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../domain/companion_models.dart';

/// 伴侣 / 好友列表状态
class CompanionDirectoryState {
  const CompanionDirectoryState({
    this.companions = const <CompanionFriendModel>[],
    this.isLoading = false,
    this.error,
  });

  final List<CompanionFriendModel> companions;
  final bool isLoading;
  final String? error;

  bool isFriend(String characterId) =>
      companions.any((c) => c.characterId == characterId);

  CompanionFriendModel? findByCharacterId(String characterId) {
    for (final c in companions) {
      if (c.characterId == characterId) return c;
    }
    return null;
  }

  CompanionDirectoryState copyWith({
    List<CompanionFriendModel>? companions,
    bool? isLoading,
    String? error,
    bool clearError = false,
  }) {
    return CompanionDirectoryState(
      companions: companions ?? this.companions,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

final companionDirectoryProvider =
    NotifierProvider<CompanionDirectoryController, CompanionDirectoryState>(
  CompanionDirectoryController.new,
);

class CompanionDirectoryController extends Notifier<CompanionDirectoryState> {
  static const String _localKeyPrefix = 'moyu_local_companions_v1_';
  bool _disposed = false;
  bool _initialized = false;

  String get _storageKey {
    final uid = ref.read(authControllerProvider).user?.id ?? 'guest';
    return '$_localKeyPrefix$uid';
  }

  @override
  CompanionDirectoryState build() {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    // 监听账号登录状态变化自动刷新好友列表
    ref.listen<AuthState>(authControllerProvider, (prev, next) {
      if (prev?.user?.id != next.user?.id) {
        unawaited(refresh());
      }
    });
    if (!_initialized) {
      _initialized = true;
      Future.microtask(refresh);
    }
    return const CompanionDirectoryState();
  }

  List<CompanionFriendModel> _sortCompanions(List<CompanionFriendModel> list) {
    final sorted = List<CompanionFriendModel>.from(list);
    sorted.sort((a, b) {
      if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
      final ta = a.lastMessageAt ?? a.addedAt ?? DateTime(2000);
      final tb = b.lastMessageAt ?? b.addedAt ?? DateTime(2000);
      return tb.compareTo(ta);
    });
    return sorted;
  }

  Future<void> _saveLocal(List<CompanionFriendModel> list) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _storageKey,
        jsonEncode(list.map((e) => e.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<List<CompanionFriendModel>> _loadLocal() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_storageKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final chars = ref.read(characterListProvider);
      return decoded.whereType<Map>().map((m) {
        final cid = (m['characterId'] ?? '').toString();
        CharacterCardModel? matched;
        for (final c in chars) {
          if (c.id == cid) {
            matched = c;
            break;
          }
        }
        return CompanionFriendModel.fromJson(
          Map<String, dynamic>.from(m),
          fallbackChar: matched,
        );
      }).toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> refresh() async {
    if (_disposed) return;
    state = state.copyWith(isLoading: true, clearError: true);
    final api = TavernApiClient.instance;
    if (api.hasToken) {
      try {
        final data = await api.getJson('/api/companions');
        if (_disposed) return;
        final chars = ref.read(characterListProvider);
        final rawList = (data['companions'] as List? ?? const []).whereType<Map>();
        final parsed = rawList.map((m) {
          final cid = (m['characterId'] ?? '').toString();
          CharacterCardModel? matched;
          for (final c in chars) {
            if (c.id == cid) {
              matched = c;
              break;
            }
          }
          return CompanionFriendModel.fromJson(
            Map<String, dynamic>.from(m),
            fallbackChar: matched,
          );
        }).toList();
        final sorted = _sortCompanions(parsed);
        state = state.copyWith(companions: sorted, isLoading: false);
        unawaited(_saveLocal(sorted));
        return;
      } catch (e) {
        if (_disposed) return;
        final cached = await _loadLocal();
        if (_disposed) return;
        state = state.copyWith(
          companions: _sortCompanions(cached),
          isLoading: false,
          error: '$e',
        );
        return;
      }
    }

    final local = await _loadLocal();
    if (_disposed) return;
    state = state.copyWith(
      companions: _sortCompanions(local),
      isLoading: false,
    );
  }

  /// 将任意角色卡（官方或导入自建卡）添加为日常好友
  Future<CompanionFriendModel?> addFriend(CharacterCardModel character) async {
    final existing = state.findByCharacterId(character.id);
    if (existing != null) return existing;

    final api = TavernApiClient.instance;
    if (api.hasToken) {
      try {
        final data = await api.postJson('/api/companions', {
          'characterId': character.id,
        });
        if (_disposed) return null;
        final compJson = data['companion'];
        if (compJson is Map) {
          final friend = CompanionFriendModel.fromJson(
            Map<String, dynamic>.from(compJson),
            fallbackChar: character,
          );
          final next = _sortCompanions([
            friend,
            ...state.companions.where((c) => c.characterId != character.id),
          ]);
          state = state.copyWith(companions: next, clearError: true);
          unawaited(_saveLocal(next));
          return friend;
        }
      } catch (_) {
        // 离线或接口异常时降级本地添加，保障流畅体验
      }
    }

    final localFriend = CompanionFriendModel.fromCharacter(character);
    final next = _sortCompanions([
      localFriend,
      ...state.companions.where((c) => c.characterId != character.id),
    ]);
    if (!_disposed) {
      state = state.copyWith(companions: next, clearError: true);
    }
    unawaited(_saveLocal(next));
    return localFriend;
  }

  Future<void> removeFriend(String characterId) async {
    final api = TavernApiClient.instance;
    if (api.hasToken) {
      try {
        await api.deleteJson('/api/companions/$characterId');
      } catch (_) {}
    }
    if (_disposed) return;
    final next =
        state.companions.where((c) => c.characterId != characterId).toList();
    state = state.copyWith(companions: next);
    unawaited(_saveLocal(next));
  }

  Future<void> togglePin(String characterId) async {
    final target = state.findByCharacterId(characterId);
    if (target == null) return;
    final nextPinned = !target.isPinned;
    final updated = target.copyWith(isPinned: nextPinned);
    upsertLocalFriend(updated);
    final api = TavernApiClient.instance;
    if (api.hasToken) {
      try {
        await api.patchJson('/api/companions/$characterId', {
          'isPinned': nextPinned,
        });
      } catch (_) {}
    }
  }

  void upsertLocalFriend(CompanionFriendModel friend) {
    if (_disposed) return;
    final next = _sortCompanions([
      friend,
      ...state.companions.where((c) => c.characterId != friend.characterId),
    ]);
    state = state.copyWith(companions: next);
    unawaited(_saveLocal(next));
  }
}

/// 单个好友日常私聊状态
class CompanionChatState {
  const CompanionChatState({
    this.companion,
    this.messages = const <CompanionMessageModel>[],
    this.sharedMemory = const CompanionSharedMemoryModel(),
    this.phone = const CompanionPhoneSnapshot(),
    this.isLoading = false,
    this.isSending = false,
    this.isRefreshingPhone = false,
    this.error,
    this.newlyRevealedIds = const <String>[],
    this.revealBatchNonce = 0,
  });

  final CompanionFriendModel? companion;
  final List<CompanionMessageModel> messages;
  final CompanionSharedMemoryModel sharedMemory;
  final CompanionPhoneSnapshot phone;
  final bool isLoading;
  final bool isSending;
  final bool isRefreshingPhone;
  final String? error;
  /// 刚完整生成并需要错峰涟漪浮现的消息 ID 列表（顺序即浮现先后顺序）
  final List<String> newlyRevealedIds;
  final int revealBatchNonce;

  CompanionChatState copyWith({
    CompanionFriendModel? companion,
    List<CompanionMessageModel>? messages,
    CompanionSharedMemoryModel? sharedMemory,
    CompanionPhoneSnapshot? phone,
    bool? isLoading,
    bool? isSending,
    bool? isRefreshingPhone,
    String? error,
    bool clearError = false,
    List<String>? newlyRevealedIds,
    int? revealBatchNonce,
  }) {
    return CompanionChatState(
      companion: companion ?? this.companion,
      messages: messages ?? this.messages,
      sharedMemory: sharedMemory ?? this.sharedMemory,
      phone: phone ?? this.phone,
      isLoading: isLoading ?? this.isLoading,
      isSending: isSending ?? this.isSending,
      isRefreshingPhone: isRefreshingPhone ?? this.isRefreshingPhone,
      error: clearError ? null : (error ?? this.error),
      newlyRevealedIds: newlyRevealedIds ?? this.newlyRevealedIds,
      revealBatchNonce: revealBatchNonce ?? this.revealBatchNonce,
    );
  }
}

final companionChatProvider = NotifierProvider.family<
    CompanionChatController, CompanionChatState, String>(
  CompanionChatController.new,
);

class CompanionChatController
    extends FamilyNotifier<CompanionChatState, String> {
  static const String _localMsgPrefix = 'moyu_local_companion_msgs_v1_';
  bool _disposed = false;
  bool _initialized = false;
  bool _loading = false;

  String get _msgStorageKey {
    final uid = ref.read(authControllerProvider).user?.id ?? 'guest';
    return '$_localMsgPrefix${uid}_$arg';
  }

  CharacterCardModel? _findCharacter() {
    final list = ref.read(characterListProvider);
    for (final c in list) {
      if (c.id == arg) return c;
    }
    return list.isNotEmpty ? list.first : null;
  }

  @override
  CompanionChatState build(String arg) {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    if (!_initialized) {
      _initialized = true;
      Future.microtask(load);
    }
    final char = _findCharacter();
    final existing =
        ref.read(companionDirectoryProvider).findByCharacterId(arg);
    return CompanionChatState(
      companion: existing ??
          (char != null ? CompanionFriendModel.fromCharacter(char) : null),
      isLoading: true,
    );
  }

  Future<void> _saveLocalMessages(List<CompanionMessageModel> msgs) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(
        _msgStorageKey,
        jsonEncode(msgs.map((e) => e.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<List<CompanionMessageModel>> _loadLocalMessages() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_msgStorageKey);
      if (raw == null || raw.isEmpty) return const [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      return decoded
          .whereType<Map>()
          .map((m) => CompanionMessageModel.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> load({bool silent = false}) async {
    if (_disposed || _loading) return;
    if (silent && state.isSending) return;
    _loading = true;
    if (!silent) {
      state = state.copyWith(isLoading: true, clearError: true);
    }
    final char = _findCharacter();
    final api = TavernApiClient.instance;

    try {
      if (api.hasToken) {
        try {
          final data = await api.getJson('/api/companions/$arg/chat');
          if (_disposed || (silent && state.isSending)) return;
          final comp = data['companion'] is Map
              ? CompanionFriendModel.fromJson(
                  Map<String, dynamic>.from(data['companion'] as Map),
                  fallbackChar: char,
                )
              : state.companion;
          final msgs = (data['messages'] as List? ?? const [])
              .whereType<Map>()
              .map(
                (m) => CompanionMessageModel.fromJson(
                  Map<String, dynamic>.from(m),
                ),
              )
              .toList();
          final sharedMem = data['sharedMemory'] is Map
              ? CompanionSharedMemoryModel.fromJson(
                  Map<String, dynamic>.from(data['sharedMemory'] as Map),
                )
              : const CompanionSharedMemoryModel();
          final phone = data['phone'] is Map
              ? CompanionPhoneSnapshot.fromJson(
                  Map<String, dynamic>.from(data['phone'] as Map),
                )
              : const CompanionPhoneSnapshot();
          state = state.copyWith(
            companion: comp,
            messages: msgs,
            sharedMemory: sharedMem,
            phone: phone,
            isLoading: false,
            newlyRevealedIds: const [],
          );
          if (comp != null) {
            ref
                .read(companionDirectoryProvider.notifier)
                .upsertLocalFriend(comp);
          }
          unawaited(_saveLocalMessages(msgs));
          return;
        } catch (e) {
          if (_disposed) return;
          if (silent && state.messages.isNotEmpty) return;
          final localMsgs = await _loadLocalMessages();
          if (_disposed) return;
          state = state.copyWith(
            messages: localMsgs,
            isLoading: false,
            error: '$e',
          );
          return;
        }
      }

      if (silent && state.messages.isNotEmpty) return;

      // 访客/本地离线预览模式
      var localMsgs = await _loadLocalMessages();
      if (_disposed) return;
      if (localMsgs.isEmpty && char != null) {
        localMsgs = [
          CompanionMessageModel(
            id: 'local_welcome_${char.id}',
            seq: 1,
            role: 'assistant',
            msgType: 'text',
            content: '嘿，刚加上好友呢～平时不想走长剧情的时候，随时来这儿找我聊天呀！',
            payload: const {'voiceSec': 4},
            createdAt: DateTime.now(),
          ),
        ];
        unawaited(_saveLocalMessages(localMsgs));
      }
      final friend = state.companion ??
          (char != null ? CompanionFriendModel.fromCharacter(char) : null);
      if (friend != null) {
        ref
            .read(companionDirectoryProvider.notifier)
            .upsertLocalFriend(friend);
      }
      state = state.copyWith(
        companion: friend,
        messages: localMsgs,
        isLoading: false,
      );
    } finally {
      _loading = false;
    }
  }

  /// 发送一条日常私聊消息（支持文本 / 位置卡 / 贴纸 / 礼物卡 / 查岗 / 一起玩）
  /// 生成期间将 isSending 置为 true，便于界面隐去文字欣赏立绘；
  /// 完整生成完毕后将返回的多条微信短气泡整体写入并触发错峰优雅浮现！
  Future<bool> sendMessage({
    String msgType = 'text',
    String content = '',
    Map<String, dynamic> payload = const <String, dynamic>{},
  }) async {
    if (state.isSending || _disposed) return false;
    final cleanText = content.trim();
    if (msgType == 'text' && cleanText.isEmpty) return false;

    final now = DateTime.now();
    final nextSeq =
        state.messages.isEmpty ? 1 : (state.messages.last.seq + 1);
    final optimisticUser = msgType == 'poke'
        ? null
        : CompanionMessageModel(
            id: 'tmp_user_${now.microsecondsSinceEpoch}',
            seq: nextSeq,
            role: 'user',
            msgType: msgType,
            content: cleanText,
            payload: payload,
            isRead: false,
            createdAt: now,
          );

    state = state.copyWith(
      messages: optimisticUser != null
          ? [...state.messages, optimisticUser]
          : state.messages,
      isSending: true,
      clearError: true,
      newlyRevealedIds: const [],
    );

    final api = TavernApiClient.instance;
    final char = _findCharacter();

    if (api.hasToken) {
      try {
        final data = await api.postChatRequest(
          '/api/companions/$arg/send',
          {
            'msgType': msgType,
            'content': cleanText,
            'payload': payload,
          },
          timeout: const Duration(seconds: 120),
        );
        if (_disposed) return false;

        final serverUser = data['userMessage'] is Map
            ? CompanionMessageModel.fromJson(
                Map<String, dynamic>.from(data['userMessage'] as Map),
              )
            : optimisticUser;
        final assistantList = (data['assistantMessages'] as List? ?? const [])
            .whereType<Map>()
            .map(
              (m) => CompanionMessageModel.fromJson(
                Map<String, dynamic>.from(m),
              ),
            )
            .toList();
        final updatedFriend = data['companion'] is Map
            ? CompanionFriendModel.fromJson(
                Map<String, dynamic>.from(data['companion'] as Map),
                fallbackChar: char,
              )
            : state.companion;
        final updatedMem = data['sharedMemory'] is Map
            ? CompanionSharedMemoryModel.fromJson(
                Map<String, dynamic>.from(data['sharedMemory'] as Map),
              )
            : state.sharedMemory;

        final baseWithoutTmp = optimisticUser != null
            ? state.messages.where((m) => m.id != optimisticUser.id).toList()
            : List<CompanionMessageModel>.from(state.messages);
        final merged = <CompanionMessageModel>[
          ...baseWithoutTmp,
          if (serverUser != null) serverUser,
          ...assistantList,
        ];

        state = state.copyWith(
          companion: updatedFriend,
          messages: merged,
          sharedMemory: updatedMem,
          isSending: false,
          newlyRevealedIds: assistantList.map((m) => m.id).toList(),
          revealBatchNonce: state.revealBatchNonce + 1,
        );
        if (updatedFriend != null) {
          ref
              .read(companionDirectoryProvider.notifier)
              .upsertLocalFriend(updatedFriend);
        }
        unawaited(_saveLocalMessages(merged));
        return true;
      } catch (e) {
        if (_disposed) return false;
        state = state.copyWith(
          isSending: false,
          messages: optimisticUser == null
              ? state.messages
              : state.messages.where((m) => m.id != optimisticUser.id).toList(),
          error: '$e',
        );
        return false;
      }
    }

    // 本地/测试离线体验兜底：延迟一小段展示静谧赏立绘，随后优雅错峰浮现多条微信短气泡
    await Future<void>.delayed(const Duration(milliseconds: 220));
    if (_disposed) return false;

    final replies = _buildLocalFallbackReplies(
      charName: char?.name ?? '旅伴',
      msgType: msgType,
      content: cleanText,
      payload: payload,
      seqStart: (optimisticUser?.seq ?? nextSeq) + 1,
    );
    final readUser = optimisticUser != null
        ? CompanionMessageModel(
            id: optimisticUser.id,
            seq: optimisticUser.seq,
            role: 'user',
            msgType: optimisticUser.msgType,
            content: optimisticUser.content,
            payload: optimisticUser.payload,
            isRead: true,
            createdAt: optimisticUser.createdAt,
          )
        : null;
    final baseWithoutTmp = optimisticUser != null
        ? state.messages.where((m) => m.id != optimisticUser.id).toList()
        : List<CompanionMessageModel>.from(state.messages);
    final merged = <CompanionMessageModel>[
      ...baseWithoutTmp,
      if (readUser != null) readUser,
      ...replies,
    ];
    final preview = replies.last.msgType == 'sticker'
        ? '[表情]'
        : replies.last.content;
    final updatedFriend = state.companion?.copyWith(
      lastMessagePreview: preview,
      lastMessageAt: DateTime.now(),
      intimacyScore: (state.companion!.intimacyScore + (msgType == 'gift' ? 3 : 1))
          .clamp(0, 100),
    );
    state = state.copyWith(
      companion: updatedFriend,
      messages: merged,
      isSending: false,
      newlyRevealedIds: replies.map((m) => m.id).toList(),
      revealBatchNonce: state.revealBatchNonce + 1,
    );
    if (updatedFriend != null) {
      ref
          .read(companionDirectoryProvider.notifier)
          .upsertLocalFriend(updatedFriend);
    }
    unawaited(_saveLocalMessages(merged));
    return true;
  }

  List<CompanionMessageModel> _buildLocalFallbackReplies({
    required String charName,
    required String msgType,
    required String content,
    required Map<String, dynamic> payload,
    required int seqStart,
  }) {
    final now = DateTime.now();
    if (msgType == 'location') {
      final place = (payload['placeName'] ?? content).toString();
      return [
        CompanionMessageModel(
          id: 'loc_a1_${now.microsecondsSinceEpoch}',
          seq: seqStart,
          role: 'assistant',
          content: '？？？',
          payload: const {'voiceSec': 2},
          createdAt: now,
        ),
        CompanionMessageModel(
          id: 'loc_a2_${now.microsecondsSinceEpoch}',
          seq: seqStart + 1,
          role: 'assistant',
          content: '你发给我的「$place」是什么鬼位置啊！！我看到名字愣了三秒',
          createdAt: now,
        ),
        CompanionMessageModel(
          id: 'loc_a3_${now.microsecondsSinceEpoch}',
          seq: seqStart + 2,
          role: 'assistant',
          msgType: 'sticker',
          content: '[震惊小狐狸]',
          payload: const {'stickerId': 'shocked_fox'},
          createdAt: now,
        ),
        CompanionMessageModel(
          id: 'loc_a4_${now.microsecondsSinceEpoch}',
          seq: seqStart + 3,
          role: 'assistant',
          content: '认真的，你到底在哪呢，发个正常地名我看看',
          createdAt: now,
        ),
      ];
    }
    if (msgType == 'gift') {
      final gift = (payload['giftName'] ?? '小礼物').toString();
      return [
        CompanionMessageModel(
          id: 'gift_a1_${now.microsecondsSinceEpoch}',
          seq: seqStart,
          role: 'assistant',
          content: '哇！？你居然偷偷给我准备了「$gift」？',
          payload: const {'voiceSec': 4},
          createdAt: now,
        ),
        CompanionMessageModel(
          id: 'gift_a2_${now.microsecondsSinceEpoch}',
          seq: seqStart + 1,
          role: 'assistant',
          msgType: 'sticker',
          content: '[心动满格]',
          payload: const {'stickerId': 'heart_spark'},
          createdAt: now,
        ),
        CompanionMessageModel(
          id: 'gift_a3_${now.microsecondsSinceEpoch}',
          seq: seqStart + 2,
          role: 'assistant',
          content: '那我就不客气收下啦，下次进酒馆剧情里我一定好好回礼给你！',
          createdAt: now,
        ),
      ];
    }
    if (msgType == 'sticker') {
      final label = (payload['label'] ?? content).toString().trim();
      final displayLabel = label.isEmpty ? '表情' : label;
      return [
        CompanionMessageModel(
          id: 'st_a1_${now.microsecondsSinceEpoch}',
          seq: seqStart,
          role: 'assistant',
          content: '哈哈哈哈你突然给我发「$displayLabel」干嘛呀～',
          payload: const {'voiceSec': 3},
          createdAt: now,
        ),
        CompanionMessageModel(
          id: 'st_a2_${now.microsecondsSinceEpoch}',
          seq: seqStart + 1,
          role: 'assistant',
          msgType: 'sticker',
          content: '[脸红猫猫]',
          payload: const {'stickerId': 'shy_cat'},
          createdAt: now,
        ),
        CompanionMessageModel(
          id: 'st_a3_${now.microsecondsSinceEpoch}',
          seq: seqStart + 2,
          role: 'assistant',
          content: '那我也回你一个贴纸，今天心情不错嘛！',
          createdAt: now,
        ),
      ];
    }
    if (msgType == 'play') {
      final game = (payload['gameName'] ?? content).toString().trim();
      final displayGame = game.isEmpty ? '小游戏' : game;
      return [
        CompanionMessageModel(
          id: 'play_a1_${now.microsecondsSinceEpoch}',
          seq: seqStart,
          role: 'assistant',
          content: '好呀！玩「$displayGame」我可不会手下留情哦～',
          payload: const {'voiceSec': 3},
          createdAt: now,
        ),
        CompanionMessageModel(
          id: 'play_a2_${now.microsecondsSinceEpoch}',
          seq: seqStart + 1,
          role: 'assistant',
          msgType: 'sticker',
          content: '[星星眼夸夸]',
          payload: const {'stickerId': 'cheer_star'},
          createdAt: now,
        ),
      ];
    }
    if (msgType == 'poke') {
      return [
        CompanionMessageModel(
          id: 'poke_a1_${now.microsecondsSinceEpoch}',
          seq: seqStart,
          role: 'assistant',
          content: '刚窝在沙发上刷着手机发呆呢，突然就弹出来你的消息啦～',
          payload: const {'voiceSec': 4},
          createdAt: now,
        ),
        CompanionMessageModel(
          id: 'poke_a2_${now.microsecondsSinceEpoch}',
          seq: seqStart + 1,
          role: 'assistant',
          content: '你现在忙完没有？要不要聊会儿天，或者直接去酒馆继续咱们上次那段剧情？',
          createdAt: now,
        ),
      ];
    }
    return [
      CompanionMessageModel(
        id: 'txt_a1_${now.microsecondsSinceEpoch}',
        seq: seqStart,
        role: 'assistant',
        content: '收到啦～看到你发来的消息我心情一下就好起来了',
        payload: const {'voiceSec': 3},
        createdAt: now,
      ),
      CompanionMessageModel(
        id: 'txt_a2_${now.microsecondsSinceEpoch}',
        seq: seqStart + 1,
        role: 'assistant',
        content: '对了，酒馆里咱们之前一起经历的事我都好好记着呢，今天想先闲聊还是等会儿回剧场继续呀？',
        createdAt: now,
      ),
    ];
  }

  Future<void> saveCompanionMemory(String note) async {
    final api = TavernApiClient.instance;
    if (api.hasToken) {
      final data = await api.putJson('/api/companions/$arg/memory', {
        'companionMemoryNote': note,
      });
      if (!_disposed && data['sharedMemory'] is Map) {
        state = state.copyWith(
          sharedMemory: CompanionSharedMemoryModel.fromJson(
            Map<String, dynamic>.from(data['sharedMemory'] as Map),
          ),
        );
      }
      return;
    }
    if (!_disposed) {
      state = state.copyWith(
        sharedMemory: state.sharedMemory.copyWith(companionMemoryNote: note),
      );
    }
  }

  /// 一键将当前好友日常重要记忆同步回该角色的酒馆剧情记忆
  Future<bool> syncMemoryToTavern() async {
    final api = TavernApiClient.instance;
    if (!api.hasToken) return false;
    final data =
        await api.postJson('/api/companions/$arg/memory/sync-to-tavern', {});
    if (!_disposed && data['sharedMemory'] is Map) {
      state = state.copyWith(
        sharedMemory: CompanionSharedMemoryModel.fromJson(
          Map<String, dynamic>.from(data['sharedMemory'] as Map),
        ),
      );
      return data['synced'] == true;
    }
    return false;
  }

  Future<void> refreshPhone() async {
    if (_disposed || state.isRefreshingPhone) return;
    state = state.copyWith(isRefreshingPhone: true);
    final api = TavernApiClient.instance;
    if (api.hasToken) {
      try {
        final data = await api.postChatRequest(
          '/api/companions/$arg/phone/refresh',
          {},
          timeout: const Duration(seconds: 120),
        );
        if (!_disposed && data['phone'] is Map) {
          state = state.copyWith(
            phone: CompanionPhoneSnapshot.fromJson(
              Map<String, dynamic>.from(data['phone'] as Map),
            ),
            isRefreshingPhone: false,
          );
          return;
        }
      } catch (e) {
        if (!_disposed) {
          state = state.copyWith(isRefreshingPhone: false, error: '$e');
        }
        return;
      }
    }
    if (!_disposed) {
      state = state.copyWith(
        phone: CompanionPhoneSnapshot(
          currentActivity: '正捧着热饮看窗口发呆，顺手刷新了一下和你的聊天界面',
          battery: 82,
          listeningSong: '月下酒馆 · Piano Ver.',
          memoNotes: const [
            '记住你刚刚跟我聊过的话题',
            '下次去酒馆剧情的时候要给你一个小惊喜',
          ],
          secretThought: '点开手机本来想看时间，结果下意识先点进了你的对话框。',
          updatedAt: DateTime.now().toIso8601String(),
        ),
        isRefreshingPhone: false,
      );
    }
  }


  Future<bool> deleteMessage(String messageId) async {
    final api = TavernApiClient.instance;
    if (api.hasToken) {
      try {
        final data = await api.deleteJson('/api/companions/$arg/messages/$messageId');
        if (_disposed) return false;
        final char = _findCharacter();
        final updatedFriend = data['companion'] is Map
            ? CompanionFriendModel.fromJson(
                Map<String, dynamic>.from(data['companion'] as Map),
                fallbackChar: char,
              )
            : state.companion;
        final next = state.messages.where((m) => m.id != messageId).toList();
        state = state.copyWith(messages: next, companion: updatedFriend);
        if (updatedFriend != null) {
          ref.read(companionDirectoryProvider.notifier).upsertLocalFriend(updatedFriend);
        }
        unawaited(_saveLocalMessages(next));
        return true;
      } catch (e) {
        if (!_disposed) state = state.copyWith(error: '$e');
        return false;
      }
    }
    final next = state.messages.where((m) => m.id != messageId).toList();
    if (!_disposed) state = state.copyWith(messages: next);
    unawaited(_saveLocalMessages(next));
    return true;
  }

  Future<bool> regenerateLastReply() async {
    if (state.isSending) return false;
    state = state.copyWith(isSending: true, clearError: true, newlyRevealedIds: const []);
    final api = TavernApiClient.instance;
    final char = _findCharacter();
    if (api.hasToken) {
      try {
        final data = await api.postChatRequest(
          '/api/companions/$arg/regenerate',
          const {},
          timeout: const Duration(seconds: 120),
        );
        if (_disposed) return false;
        final deletedIds = (data['deletedMessageIds'] as List? ?? const [])
            .map((e) => e.toString())
            .toSet();
        final assistantList = (data['assistantMessages'] as List? ?? const [])
            .whereType<Map>()
            .map((m) => CompanionMessageModel.fromJson(Map<String, dynamic>.from(m)))
            .toList();
        final updatedFriend = data['companion'] is Map
            ? CompanionFriendModel.fromJson(
                Map<String, dynamic>.from(data['companion'] as Map),
                fallbackChar: char,
              )
            : state.companion;
        final base = state.messages.where((m) => !deletedIds.contains(m.id)).toList();
        final merged = [...base, ...assistantList];
        state = state.copyWith(
          companion: updatedFriend,
          messages: merged,
          isSending: false,
          newlyRevealedIds: assistantList.map((m) => m.id).toList(),
          revealBatchNonce: state.revealBatchNonce + 1,
        );
        if (updatedFriend != null) {
          ref.read(companionDirectoryProvider.notifier).upsertLocalFriend(updatedFriend);
        }
        unawaited(_saveLocalMessages(merged));
        return true;
      } catch (e) {
        if (!_disposed) state = state.copyWith(isSending: false, error: '$e');
        return false;
      }
    }
    if (!_disposed) state = state.copyWith(isSending: false);
    return false;
  }

  /// 续写伴侣指定文本气泡（保留原文，仅紧贴末尾拼接下文，不重写替换）
  Future<({bool ok, String? previousContent, String? continuation})>
      continueAssistantMessage(String messageId) async {
    if (state.isSending) {
      return (ok: false, previousContent: null, continuation: null);
    }
    final idx = state.messages.indexWhere((m) => m.id == messageId);
    if (idx == -1) {
      return (ok: false, previousContent: null, continuation: null);
    }
    final target = state.messages[idx];
    if (target.isUser ||
        target.msgType != 'text' ||
        target.content.trim().isEmpty) {
      return (ok: false, previousContent: null, continuation: null);
    }

    state = state.copyWith(isSending: true, clearError: true);
    final api = TavernApiClient.instance;
    final char = _findCharacter();
    if (api.hasToken) {
      try {
        final data = await api.postChatRequest(
          '/api/companions/$arg/messages/$messageId/continue',
          const <String, dynamic>{},
          timeout: const Duration(seconds: 120),
        );
        if (_disposed) {
          return (ok: false, previousContent: null, continuation: null);
        }
        final msgRaw = data['message'];
        if (msgRaw is! Map) {
          state = state.copyWith(isSending: false);
          return (ok: false, previousContent: null, continuation: null);
        }
        final updatedMsg = CompanionMessageModel.fromJson(
          Map<String, dynamic>.from(msgRaw),
        );
        final updatedFriend = data['companion'] is Map
            ? CompanionFriendModel.fromJson(
                Map<String, dynamic>.from(data['companion'] as Map),
                fallbackChar: char,
              )
            : state.companion;
        final next = state.messages
            .map((m) => m.id == updatedMsg.id ? updatedMsg : m)
            .toList();
        state = state.copyWith(
          companion: updatedFriend,
          messages: next,
          isSending: false,
        );
        if (updatedFriend != null) {
          ref
              .read(companionDirectoryProvider.notifier)
              .upsertLocalFriend(updatedFriend);
        }
        unawaited(_saveLocalMessages(next));
        return (
          ok: true,
          previousContent:
              data['previousContent']?.toString() ?? target.content,
          continuation: data['continuation']?.toString() ?? '',
        );
      } catch (e) {
        if (!_disposed) {
          state = state.copyWith(isSending: false, error: '$e');
        }
        return (ok: false, previousContent: null, continuation: null);
      }
    }

    // 离线 / 演示模式降级续写（保留原文接续）
    const fallbackCont = '……对了，刚才话说到一半，我还想再多听听你这边接下来的想法呢。';
    final merged = '${target.content.trimRight()}$fallbackCont';
    final updatedMsg = CompanionMessageModel(
      id: target.id,
      seq: target.seq,
      role: target.role,
      content: merged,
      msgType: target.msgType,
      payload: target.payload,
      isRead: target.isRead,
      createdAt: target.createdAt,
    );
    final next = state.messages
        .map((m) => m.id == updatedMsg.id ? updatedMsg : m)
        .toList();
    if (!_disposed) {
      state = state.copyWith(messages: next, isSending: false);
    }
    unawaited(_saveLocalMessages(next));
    return (
      ok: true,
      previousContent: target.content,
      continuation: fallbackCont,
    );
  }

  Future<bool> pinMessageToMemory(String snippet) async {
    final clean = snippet.trim();
    if (clean.isEmpty) return false;
    final existing = state.sharedMemory.companionMemoryNote.trim();
    final entry = clean.length > 160 ? '${clean.substring(0, 160)}…' : clean;
    final nextNote = existing.isEmpty ? entry : '$existing\n• $entry';
    await saveCompanionMemory(nextNote);
    return true;
  }

  Future<void> clearMessages() async {
    final api = TavernApiClient.instance;
    if (api.hasToken) {
      try {
        await api.deleteJson('/api/companions/$arg/messages');
      } catch (_) {}
    }
    if (!_disposed) {
      state = state.copyWith(
        messages: const [],
        newlyRevealedIds: const [],
      );
    }
    unawaited(_saveLocalMessages(const []));
  }
}
