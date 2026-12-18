import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../domain/companion_models.dart';

class CompanionGroupListState {
  const CompanionGroupListState({
    this.groups = const <CompanionGroupModel>[],
    this.isLoading = false,
    this.error,
  });

  final List<CompanionGroupModel> groups;
  final bool isLoading;
  final String? error;

  CompanionGroupListState copyWith({
    List<CompanionGroupModel>? groups,
    bool? isLoading,
    String? error,
    bool clearError = false,
  }) {
    return CompanionGroupListState(
      groups: groups ?? this.groups,
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

final companionGroupListProvider =
    NotifierProvider<CompanionGroupListController, CompanionGroupListState>(
  CompanionGroupListController.new,
);

class CompanionGroupListController extends Notifier<CompanionGroupListState> {
  bool _disposed = false;
  bool _initialized = false;

  @override
  CompanionGroupListState build() {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    ref.listen<AuthState>(authControllerProvider, (prev, next) {
      if (prev?.user?.id != next.user?.id) {
        unawaited(refresh());
      }
    });
    if (!_initialized) {
      _initialized = true;
      Future.microtask(refresh);
    }
    return const CompanionGroupListState();
  }

  Future<void> refresh() async {
    if (_disposed) return;
    final api = TavernApiClient.instance;
    if (!api.hasToken) return;
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final data = await api.getJson('/api/companion/groups');
      if (_disposed) return;
      final chars = ref.read(characterListProvider);
      final list = (data['groups'] as List? ?? const [])
          .whereType<Map>()
          .map(
            (g) => CompanionGroupModel.fromJson(
              Map<String, dynamic>.from(g),
              allCharacters: chars,
            ),
          )
          .toList();
      state = state.copyWith(groups: list, isLoading: false);
    } catch (e) {
      if (!_disposed) {
        state = state.copyWith(isLoading: false, error: '$e');
      }
    }
  }

  Future<CompanionGroupModel?> createGroup({
    required String name,
    required List<CharacterCardModel> selectedCharacters,
  }) async {
    if (selectedCharacters.length < 2 || selectedCharacters.length > 5) {
      return null;
    }
    final api = TavernApiClient.instance;
    if (api.hasToken) {
      try {
        final data = await api.postJson('/api/companion/groups', {
          'name': name.trim(),
          'characterIds': selectedCharacters.map((c) => c.id).toList(),
        });
        if (_disposed) return null;
        final chars = ref.read(characterListProvider);
        if (data['group'] is Map) {
          final created = CompanionGroupModel.fromJson(
            Map<String, dynamic>.from(data['group'] as Map),
            allCharacters: chars,
          );
          state = state.copyWith(groups: [created, ...state.groups]);
          return created;
        }
      } catch (e) {
        if (!_disposed) state = state.copyWith(error: '$e');
        return null;
      }
    }
    final local = CompanionGroupModel(
      id: 'local_grp_${DateTime.now().millisecondsSinceEpoch}',
      name: name.trim().isNotEmpty
          ? name.trim()
          : '${selectedCharacters.take(3).map((c) => c.name).join('、')}的小群',
      memberIds: selectedCharacters.map((c) => c.id).toList(),
      members: selectedCharacters
          .map(
            (c) => CompanionGroupMemberModel(
              characterId: c.id,
              name: c.name,
              title: c.title,
              accentColor: c.accentColor,
              portraitUrl: c.avatarMediaSource ?? c.portraitAssetOrUrl ?? '',
              portraitType: c.effectivePortraitType.name,
            ),
          )
          .toList(),
      lastMessagePreview: '群聊已建立，发句话打个招呼吧～',
      lastMessageAt: DateTime.now(),
      createdAt: DateTime.now(),
    );
    state = state.copyWith(groups: [local, ...state.groups]);
    return local;
  }

  void upsertGroup(CompanionGroupModel group) {
    final idx = state.groups.indexWhere((g) => g.id == group.id);
    final next = List<CompanionGroupModel>.from(state.groups);
    if (idx >= 0) {
      next[idx] = group;
    } else {
      next.insert(0, group);
    }
    state = state.copyWith(groups: next);
  }

  Future<void> deleteGroup(String groupId) async {
    final api = TavernApiClient.instance;
    if (api.hasToken && !groupId.startsWith('local_grp_')) {
      try {
        await api.deleteJson('/api/companion/groups/$groupId');
      } catch (_) {}
    }
    if (!_disposed) {
      state = state.copyWith(
        groups: state.groups.where((g) => g.id != groupId).toList(),
      );
    }
  }
}

class CompanionGroupChatState {
  const CompanionGroupChatState({
    this.group,
    this.messages = const <CompanionGroupMessageModel>[],
    this.replyMode = CompanionGroupReplyMode.smart,
    this.isLoading = false,
    this.isSending = false,
    this.error,
  });

  final CompanionGroupModel? group;
  final List<CompanionGroupMessageModel> messages;
  final CompanionGroupReplyMode replyMode;
  final bool isLoading;
  final bool isSending;
  final String? error;

  CompanionGroupChatState copyWith({
    CompanionGroupModel? group,
    List<CompanionGroupMessageModel>? messages,
    CompanionGroupReplyMode? replyMode,
    bool? isLoading,
    bool? isSending,
    String? error,
    bool clearError = false,
  }) {
    return CompanionGroupChatState(
      group: group ?? this.group,
      messages: messages ?? this.messages,
      replyMode: replyMode ?? this.replyMode,
      isLoading: isLoading ?? this.isLoading,
      isSending: isSending ?? this.isSending,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

final companionGroupChatProvider = NotifierProvider.family<
    CompanionGroupChatController, CompanionGroupChatState, String>(
  CompanionGroupChatController.new,
);

class CompanionGroupChatController
    extends FamilyNotifier<CompanionGroupChatState, String> {
  bool _disposed = false;
  bool _initialized = false;

  @override
  CompanionGroupChatState build(String arg) {
    _disposed = false;
    ref.onDispose(() => _disposed = true);
    if (!_initialized) {
      _initialized = true;
      Future.microtask(load);
    }
    return const CompanionGroupChatState(isLoading: true);
  }

  String get _replyModePrefKey => 'moyu_group_reply_mode_v1_$arg';

  Future<void> _restoreReplyMode() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final raw = sp.getString(_replyModePrefKey);
      if (raw != null && !_disposed) {
        state = state.copyWith(
          replyMode: CompanionGroupReplyMode.fromApiValue(raw),
        );
      }
    } catch (_) {}
  }

  Future<void> setReplyMode(CompanionGroupReplyMode mode) async {
    state = state.copyWith(replyMode: mode);
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setString(_replyModePrefKey, mode.apiValue);
    } catch (_) {}
  }

  Future<void> load() async {
    if (_disposed) return;
    unawaited(_restoreReplyMode());
    final api = TavernApiClient.instance;
    final chars = ref.read(characterListProvider);
    if (api.hasToken && !arg.startsWith('local_grp_')) {
      try {
        final data = await api.getJson('/api/companion/groups/$arg/messages');
        if (_disposed) return;
        final group = data['group'] is Map
            ? CompanionGroupModel.fromJson(
                Map<String, dynamic>.from(data['group'] as Map),
                allCharacters: chars,
              )
            : null;
        final msgs = (data['messages'] as List? ?? const [])
            .whereType<Map>()
            .map(
              (m) => CompanionGroupMessageModel.fromJson(
                Map<String, dynamic>.from(m),
              ),
            )
            .toList();
        state = state.copyWith(group: group, messages: msgs, isLoading: false, clearError: true);
        return;
      } catch (e) {
        if (!_disposed) {
          state = state.copyWith(isLoading: false, error: '$e');
        }
        return;
      }
    }
    final list = ref.read(companionGroupListProvider).groups;
    CompanionGroupModel? found;
    for (final g in list) {
      if (g.id == arg) {
        found = g;
        break;
      }
    }
    if (!_disposed) {
      state = state.copyWith(group: found, isLoading: false);
    }
  }

  Future<bool> sendMessage({
    String msgType = 'text',
    String content = '',
    Map<String, dynamic> payload = const <String, dynamic>{},
    List<String> mentions = const <String>[],
    Map<String, dynamic>? replyTo,
  }) async {
    if (state.isSending) return false;
    final cleanText = content.trim();
    if (msgType == 'text' && cleanText.isEmpty) return false;

    final now = DateTime.now();
    final nextSeq = (state.messages.isEmpty ? 0 : state.messages.last.seq) + 1;
    final fullPayload = <String, dynamic>{
      ...payload,
      if (replyTo != null) 'replyTo': replyTo,
      if (mentions.isNotEmpty) 'mentions': mentions,
    };
    final optimistic = CompanionGroupMessageModel(
      id: 'tmp_gmsg_${now.microsecondsSinceEpoch}',
      seq: nextSeq,
      role: 'user',
      speakerName: '我',
      msgType: msgType,
      content: cleanText,
      payload: fullPayload,
      createdAt: now,
    );

    state = state.copyWith(
      messages: [...state.messages, optimistic],
      isSending: true,
      clearError: true,
    );

    final api = TavernApiClient.instance;
    final chars = ref.read(characterListProvider);
    if (api.hasToken && !arg.startsWith('local_grp_')) {
      try {
        final data = await api.postChatRequest(
          '/api/companion/groups/$arg/send',
          {
            'msgType': msgType,
            'content': cleanText,
            'payload': fullPayload,
            'mentions': mentions,
            'replyMode': state.replyMode.apiValue,
            if (replyTo != null) 'replyTo': replyTo,
          },
          timeout: const Duration(seconds: 120),
        );
        if (_disposed) return false;
        final serverUser = data['userMessage'] is Map
            ? CompanionGroupMessageModel.fromJson(
                Map<String, dynamic>.from(data['userMessage'] as Map),
              )
            : optimistic;
        final assistantList = (data['assistantMessages'] as List? ?? const [])
            .whereType<Map>()
            .map(
              (m) => CompanionGroupMessageModel.fromJson(
                Map<String, dynamic>.from(m),
              ),
            )
            .toList();
        final updatedGroup = data['group'] is Map
            ? CompanionGroupModel.fromJson(
                Map<String, dynamic>.from(data['group'] as Map),
                allCharacters: chars,
              )
            : state.group;
        final base = state.messages.where((m) => m.id != optimistic.id).toList();
        state = state.copyWith(
          group: updatedGroup,
          messages: [...base, serverUser, ...assistantList],
          isSending: false,
        );
        if (updatedGroup != null) {
          ref.read(companionGroupListProvider.notifier).upsertGroup(updatedGroup);
        }
        return true;
      } catch (e) {
        if (!_disposed) {
          state = state.copyWith(
            messages: state.messages.where((m) => m.id != optimistic.id).toList(),
            isSending: false,
            error: '$e',
          );
        }
        return false;
      }
    }

    // 本地兜底回复（与服务端 replyMode / 轮流接龙保持一致）
    final members = state.group?.members ?? const <CompanionGroupMemberModel>[];
    final selected = _pickLocalSpeakers(members, mentions: mentions);
    final localReplies = <CompanionGroupMessageModel>[];
    final stickerLabel = (payload['label'] ?? cleanText).toString().trim();
    for (var i = 0; i < selected.length; i++) {
      final m = selected[i];
      localReplies.add(
        CompanionGroupMessageModel(
          id: 'local_gmsg_${now.microsecondsSinceEpoch}_$i',
          seq: nextSeq + 1 + i,
          role: 'assistant',
          speakerCharacterId: m.characterId,
          speakerName: m.name,
          msgType: 'text',
          content: msgType == 'sticker'
              ? (i == 0
                  ? '哈哈哈哈你在群里刷「${stickerLabel.isEmpty ? '表情' : stickerLabel}」也太可爱了吧！'
                  : '斗图是吧？我也存了超多表情包！')
              : (i == 0
                  ? '哈哈收到！大家一起聊真热闹呀～'
                  : '算我一个，这话题我超感兴趣！'),
          createdAt: now.add(Duration(milliseconds: 80 * (i + 1))),
        ),
      );
    }
    if (!_disposed) {
      state = state.copyWith(
        messages: [...state.messages, ...localReplies],
        isSending: false,
      );
    }
    return true;
  }

  List<CompanionGroupMemberModel> _pickLocalSpeakers(
    List<CompanionGroupMemberModel> members, {
    List<String> mentions = const <String>[],
  }) {
    if (members.isEmpty) return const [];
    final recentIds = state.messages.reversed
        .where((m) => !m.isUser && m.speakerCharacterId.isNotEmpty)
        .take(6)
        .map((m) => m.speakerCharacterId)
        .toList();
    final byId = {for (final m in members) m.characterId: m};
    final chosen = <CompanionGroupMemberModel>[
      for (final id in mentions)
        if (byId.containsKey(id)) byId[id]!,
    ];
    final rotated = List<CompanionGroupMemberModel>.from(members)
      ..sort((a, b) {
        final ia = recentIds.indexOf(a.characterId);
        final ib = recentIds.indexOf(b.characterId);
        final pa = ia == -1 ? 0 : (recentIds.length - ia);
        final pb = ib == -1 ? 0 : (recentIds.length - ib);
        return pa.compareTo(pb);
      });
    final unchosen = rotated.where((m) => !chosen.contains(m)).toList();

    switch (state.replyMode) {
      case CompanionGroupReplyMode.all:
        return [...chosen, ...unchosen].take(5).toList();
      case CompanionGroupReplyMode.strictMention:
        if (chosen.isNotEmpty) return chosen.take(3).toList();
        return rotated.take(1).toList();
      case CompanionGroupReplyMode.smart:
        if (chosen.isNotEmpty) {
          if (chosen.length == 1 && unchosen.isNotEmpty) {
            return [chosen.first, unchosen.first];
          }
          return chosen.take(3).toList();
        }
        return rotated.take(members.length >= 3 ? 3 : members.length).toList();
    }
  }

  Future<bool> nudgeGroup() async {
    if (state.isSending) return false;
    state = state.copyWith(isSending: true, clearError: true);
    final api = TavernApiClient.instance;
    final chars = ref.read(characterListProvider);
    if (api.hasToken && !arg.startsWith('local_grp_')) {
      try {
        final data = await api.postChatRequest(
          '/api/companion/groups/$arg/nudge',
          {'replyMode': state.replyMode.apiValue},
          timeout: const Duration(seconds: 90),
        );
        if (_disposed) return false;
        final assistantList = (data['assistantMessages'] as List? ?? const [])
            .whereType<Map>()
            .map(
              (m) => CompanionGroupMessageModel.fromJson(
                Map<String, dynamic>.from(m),
              ),
            )
            .toList();
        final updatedGroup = data['group'] is Map
            ? CompanionGroupModel.fromJson(
                Map<String, dynamic>.from(data['group'] as Map),
                allCharacters: chars,
              )
            : state.group;
        state = state.copyWith(
          group: updatedGroup,
          messages: [...state.messages, ...assistantList],
          isSending: false,
        );
        if (updatedGroup != null) {
          ref.read(companionGroupListProvider.notifier).upsertGroup(updatedGroup);
        }
        return true;
      } catch (e) {
        if (!_disposed) {
          state = state.copyWith(isSending: false, error: '$e');
        }
        return false;
      }
    }

    final members = state.group?.members ?? const <CompanionGroupMemberModel>[];
    final picked = _pickLocalSpeakers(members).take(2).toList();
    final now = DateTime.now();
    final nextSeq = (state.messages.isEmpty ? 0 : state.messages.last.seq) + 1;
    final localBanter = <CompanionGroupMessageModel>[
      for (var i = 0; i < picked.length; i++)
        CompanionGroupMessageModel(
          id: 'local_gnudge_${now.microsecondsSinceEpoch}_$i',
          seq: nextSeq + i,
          role: 'assistant',
          speakerCharacterId: picked[i].characterId,
          speakerName: picked[i].name,
          msgType: 'text',
          content: i == 0
              ? '话说回来，大家今天过得怎么样呀～'
              : '群里突然安静下来还有点不习惯呢！',
          createdAt: now.add(Duration(milliseconds: 60 * (i + 1))),
        ),
    ];
    if (!_disposed) {
      state = state.copyWith(
        messages: [...state.messages, ...localBanter],
        isSending: false,
      );
    }
    return true;
  }

  Future<void> clearMessages() async {
    final api = TavernApiClient.instance;
    if (api.hasToken && !arg.startsWith('local_grp_')) {
      try {
        await api.deleteJson('/api/companion/groups/$arg/messages');
      } catch (_) {}
    }
    if (!_disposed) {
      state = state.copyWith(messages: const []);
    }
  }
}
