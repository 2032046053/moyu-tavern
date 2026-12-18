import 'package:flutter/material.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../characters/domain/character.dart';

/// 角色好友 / 伴侣条目（对应好友通讯录列表中的每一行）
class CompanionFriendModel {
  const CompanionFriendModel({
    required this.id,
    required this.characterId,
    required this.characterName,
    required this.characterTitle,
    required this.accentColor,
    required this.portraitUrl,
    this.portraitType = 'image',
    this.nicknameAlias = '',
    this.intimacyScore = 60,
    this.moodEmoji = '🌸',
    this.statusText = '在线 · 等你发消息',
    this.isPinned = false,
    this.daysTogether = 1,
    this.lastMessagePreview = '',
    this.lastMessageAt,
    this.addedAt,
    this.hasTavernMemory = false,
    this.presetId = '',
    this.llmConfig = const <String, dynamic>{},
    this.voiceId = '',
    this.voiceReplyMode = 'occasional',
  });

  final String id;
  final String characterId;
  final String characterName;
  final String characterTitle;
  final Color accentColor;
  final String portraitUrl;
  final String portraitType;
  final String nicknameAlias;
  final int intimacyScore;
  final String moodEmoji;
  final String statusText;
  final bool isPinned;
  final int daysTogether;
  final String lastMessagePreview;
  final DateTime? lastMessageAt;
  final DateTime? addedAt;
  final bool hasTavernMemory;
  final String presetId;
  final Map<String, dynamic> llmConfig;
  final String voiceId;
  final String voiceReplyMode;

  String get displayName =>
      nicknameAlias.trim().isNotEmpty ? nicknameAlias.trim() : characterName;

  CompanionFriendModel copyWith({
    String? nicknameAlias,
    int? intimacyScore,
    String? moodEmoji,
    String? statusText,
    bool? isPinned,
    int? daysTogether,
    String? lastMessagePreview,
    DateTime? lastMessageAt,
    bool? hasTavernMemory,
  }) {
    return CompanionFriendModel(
      id: id,
      characterId: characterId,
      characterName: characterName,
      characterTitle: characterTitle,
      accentColor: accentColor,
      portraitUrl: portraitUrl,
      portraitType: portraitType,
      nicknameAlias: nicknameAlias ?? this.nicknameAlias,
      intimacyScore: intimacyScore ?? this.intimacyScore,
      moodEmoji: moodEmoji ?? this.moodEmoji,
      statusText: statusText ?? this.statusText,
      isPinned: isPinned ?? this.isPinned,
      daysTogether: daysTogether ?? this.daysTogether,
      lastMessagePreview: lastMessagePreview ?? this.lastMessagePreview,
      lastMessageAt: lastMessageAt ?? this.lastMessageAt,
      addedAt: addedAt,
      hasTavernMemory: hasTavernMemory ?? this.hasTavernMemory,
    );
  }

  static Color _parseHexColor(String? hex) {
    final clean = (hex ?? '').replaceAll('#', '').trim();
    if (clean.length == 6) {
      final v = int.tryParse('FF$clean', radix: 16);
      if (v != null) return Color(v);
    }
    return const Color(0xFFFB7299);
  }

  factory CompanionFriendModel.fromJson(
    Map<String, dynamic> json, {
    CharacterCardModel? fallbackChar,
  }) {
    DateTime? parseDt(dynamic raw) {
      if (raw is String && raw.trim().isNotEmpty) {
        return DateTime.tryParse(raw.trim());
      }
      return null;
    }

    return CompanionFriendModel(
      id: (json['id'] ?? 'cmp_${json['characterId'] ?? ''}').toString(),
      characterId: (json['characterId'] ?? fallbackChar?.id ?? '').toString(),
      characterName:
          (json['characterName'] ?? fallbackChar?.name ?? '旅伴').toString(),
      characterTitle:
          (json['characterTitle'] ?? fallbackChar?.title ?? '').toString(),
      accentColor: json['accentHex'] != null
          ? _parseHexColor(json['accentHex']?.toString())
          : (fallbackChar?.accentColor ?? const Color(0xFFFB7299)),
      portraitUrl: (json['portraitUrl'] ??
              fallbackChar?.avatarMediaSource ??
              fallbackChar?.portraitAssetOrUrl ??
              '')
          .toString(),
      portraitType: (json['portraitType'] ?? 'image').toString(),
      nicknameAlias: (json['nicknameAlias'] ?? '').toString(),
      intimacyScore: (json['intimacyScore'] as num?)?.round() ?? 60,
      moodEmoji: (json['moodEmoji'] ?? '🌸').toString(),
      statusText: (json['statusText'] ?? '在线 · 等你发消息').toString(),
      isPinned: json['isPinned'] == true,
      daysTogether: ((json['daysTogether'] as num?)?.round() ?? 1).clamp(1, 99999),
      lastMessagePreview: (json['lastMessagePreview'] ?? '').toString(),
      lastMessageAt: parseDt(json['lastMessageAt']),
      addedAt: parseDt(json['addedAt']),
      hasTavernMemory: json['hasTavernMemory'] == true,
      presetId: (json['presetId'] ?? '').toString(),
      llmConfig: json['llmConfig'] is Map
          ? Map<String, dynamic>.from(json['llmConfig'] as Map)
          : const <String, dynamic>{},
      voiceId: (json['voiceId'] ?? '').toString(),
      voiceReplyMode: (json['voiceReplyMode'] ?? 'occasional').toString(),
    );
  }

  factory CompanionFriendModel.fromCharacter(
    CharacterCardModel char, {
    String? lastMessagePreview,
    DateTime? addedAt,
    DateTime? lastMessageAt,
    bool hasTavernMemory = false,
  }) {
    final now = DateTime.now();
    final joined = addedAt ?? now;
    final days = (now.difference(joined).inDays + 1).clamp(1, 99999);
    return CompanionFriendModel(
      id: 'local_cmp_${char.id}',
      characterId: char.id,
      characterName: char.name,
      characterTitle: char.title,
      accentColor: char.accentColor,
      portraitUrl: char.avatarMediaSource ?? char.portraitAssetOrUrl ?? '',
      portraitType: char.effectivePortraitType.name,
      intimacyScore: char.initialAffinity.clamp(0, 100),
      moodEmoji: '🌸',
      statusText: '在线 · 等你找我聊天',
      daysTogether: days,
      lastMessagePreview: lastMessagePreview ?? '加好友啦，日常随时找我唠嗑～',
      lastMessageAt: lastMessageAt ?? now,
      addedAt: joined,
      hasTavernMemory: hasTavernMemory,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'characterId': characterId,
        'characterName': characterName,
        'characterTitle': characterTitle,
        'accentHex':
            '#${accentColor.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}',
        'portraitUrl': portraitUrl,
        'portraitType': portraitType,
        'nicknameAlias': nicknameAlias,
        'intimacyScore': intimacyScore,
        'moodEmoji': moodEmoji,
        'statusText': statusText,
        'isPinned': isPinned,
        'daysTogether': daysTogether,
        'lastMessagePreview': lastMessagePreview,
        'lastMessageAt': lastMessageAt?.toIso8601String(),
        'addedAt': addedAt?.toIso8601String(),
        'hasTavernMemory': hasTavernMemory,
        'presetId': presetId,
        'llmConfig': llmConfig,
        'voiceId': voiceId,
        'voiceReplyMode': voiceReplyMode,
      };
}

/// 好友日常私聊单条消息（支持文本 / 位置卡 / 贴纸 / 礼物卡 / 语音秒数）
class CompanionMessageModel {
  const CompanionMessageModel({
    required this.id,
    required this.seq,
    required this.role,
    this.msgType = 'text',
    required this.content,
    this.payload = const <String, dynamic>{},
    this.isRead = true,
    this.createdAt,
  });

  final String id;
  final int seq;
  final String role; // 'user' | 'assistant'
  final String msgType; // 'text' | 'location' | 'sticker' | 'gift' | 'voice'
  final String content;
  final Map<String, dynamic> payload;
  final bool isRead;
  final DateTime? createdAt;

  bool get isUser => role == 'user';

  int get voiceSec => (payload['voiceSec'] as num?)?.round() ?? 0;

  bool get isVoice => msgType == 'voice';

  String get audioUrl => (payload['audioUrl'] ?? '').toString();

  int get durationSec =>
      (payload['durationSec'] as num?)?.round() ??
      (voiceSec > 0 ? voiceSec : 4);

  String get transcript => (payload['transcript'] ?? content).toString();

  Map<String, dynamic>? get replyTo => payload['replyTo'] is Map
      ? Map<String, dynamic>.from(payload['replyTo'] as Map)
      : null;

  factory CompanionMessageModel.fromJson(Map<String, dynamic> json) {
    final rawPayload = json['payload'];
    final parsedPayload = rawPayload is Map
        ? Map<String, dynamic>.from(rawPayload)
        : const <String, dynamic>{};
    return CompanionMessageModel(
      id: (json['id'] ?? '').toString(),
      seq: (json['seq'] as num?)?.round() ?? 0,
      role: (json['role'] ?? 'assistant').toString(),
      msgType: (json['msgType'] ?? 'text').toString(),
      content: (json['content'] ?? '').toString(),
      payload: parsedPayload,
      isRead: json['isRead'] != false,
      createdAt: json['createdAt'] is String
          ? DateTime.tryParse(json['createdAt'].toString())
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'seq': seq,
        'role': role,
        'msgType': msgType,
        'content': content,
        'payload': payload,
        'isRead': isRead,
        'createdAt': createdAt?.toIso8601String(),
      };
}

/// 跨模式共享记忆快照（完整汇聚酒馆正式剧情记忆 + 关系变量 + 好友日常记忆）
class CompanionSharedMemoryModel {
  const CompanionSharedMemoryModel({
    this.hasTavernSession = false,
    this.tavernChatId,
    this.tavernMemoryNote = '',
    this.tavernMergedSummary = '',
    this.storyState = const <String, dynamic>{},
    this.recentTavernHighlights = const <String>[],
    this.companionMemoryNote = '',
  });

  final bool hasTavernSession;
  final String? tavernChatId;
  final String tavernMemoryNote;
  final String tavernMergedSummary;
  final Map<String, dynamic> storyState;
  final List<String> recentTavernHighlights;
  final String companionMemoryNote;

  bool get hasAnyTavernMemory =>
      tavernMemoryNote.trim().isNotEmpty ||
      tavernMergedSummary.trim().isNotEmpty ||
      recentTavernHighlights.isNotEmpty;

  factory CompanionSharedMemoryModel.fromJson(Map<String, dynamic> json) {
    final rawHighlights = json['recentTavernHighlights'];
    final highlights = rawHighlights is List
        ? rawHighlights
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    final rawState = json['storyState'];
    return CompanionSharedMemoryModel(
      hasTavernSession: json['hasTavernSession'] == true,
      tavernChatId: json['tavernChatId']?.toString(),
      tavernMemoryNote: (json['tavernMemoryNote'] ?? '').toString(),
      tavernMergedSummary: (json['tavernMergedSummary'] ?? '').toString(),
      storyState: rawState is Map
          ? Map<String, dynamic>.from(rawState)
          : const <String, dynamic>{},
      recentTavernHighlights: highlights,
      companionMemoryNote: (json['companionMemoryNote'] ?? '').toString(),
    );
  }

  CompanionSharedMemoryModel copyWith({
    String? tavernMemoryNote,
    String? companionMemoryNote,
  }) {
    return CompanionSharedMemoryModel(
      hasTavernSession: hasTavernSession,
      tavernChatId: tavernChatId,
      tavernMemoryNote: tavernMemoryNote ?? this.tavernMemoryNote,
      tavernMergedSummary: tavernMergedSummary,
      storyState: storyState,
      recentTavernHighlights: recentTavernHighlights,
      companionMemoryNote: companionMemoryNote ?? this.companionMemoryNote,
    );
  }
}

/// TA 的手机 / 此刻生活动态
class CompanionPhoneSnapshot {
  const CompanionPhoneSnapshot({
    this.currentActivity = '窝在沙发上刷手机，顺便等你消息',
    this.battery = 76,
    this.listeningSong = '星光慢摇 · Lo-Fi Night',
    this.memoNotes = const <String>[
      '记得下次见到你把想说的话当面讲出来',
      '买点你可能会喜欢的小零食',
    ],
    this.secretThought = '其实刚刚瞄了三遍手机屏幕，就在等你的红点亮起来。',
    this.updatedAt = '',
  });

  final String currentActivity;
  final int battery;
  final String listeningSong;
  final List<String> memoNotes;
  final String secretThought;
  final String updatedAt;

  factory CompanionPhoneSnapshot.fromJson(Map<String, dynamic> json) {
    final rawMemos = json['memoNotes'];
    final memos = rawMemos is List
        ? rawMemos
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    return CompanionPhoneSnapshot(
      currentActivity: (json['currentActivity'] ??
              '窝在沙发上刷手机，顺便等你消息')
          .toString(),
      battery: ((json['battery'] as num?)?.round() ?? 76).clamp(5, 100),
      listeningSong:
          (json['listeningSong'] ?? '星光慢摇 · Lo-Fi Night').toString(),
      memoNotes: memos.isNotEmpty
          ? memos
          : const ['今天也在悄悄记挂你', '待会儿问问你吃过饭没'],
      secretThought: (json['secretThought'] ??
              '其实一直在等你主动发消息过来。')
          .toString(),
      updatedAt: (json['updatedAt'] ?? '').toString(),
    );
  }
}

/// 原创高颜值萌宠/二次元大贴纸定义（零外链依赖，离线秒开清晰渲染）
class CompanionStickerOption {
  const CompanionStickerOption({
    required this.id,
    required this.label,
    required this.emoji,
    required this.badgeText,
    required this.bgStart,
    required this.bgEnd,
    required this.ringColor,
  });

  final String id;
  final String label;
  final String emoji;
  final String badgeText;
  final Color bgStart;
  final Color bgEnd;
  final Color ringColor;

  static const List<CompanionStickerOption> catalog = [
    CompanionStickerOption(
      id: 'shocked_fox',
      label: '震惊小狐狸',
      emoji: '🦊',
      badgeText: '啊?!',
      bgStart: Color(0xFFFFF1E6),
      bgEnd: Color(0xFFFFD6B3),
      ringColor: Color(0xFFFF7A2F),
    ),
    CompanionStickerOption(
      id: 'shy_cat',
      label: '脸红猫猫',
      emoji: '🐱',
      badgeText: '呜哇///',
      bgStart: Color(0xFFFFEEF4),
      bgEnd: Color(0xFFFFCEE0),
      ringColor: Color(0xFFFB7299),
    ),
    CompanionStickerOption(
      id: 'angry_bun',
      label: '气鼓鼓',
      emoji: '😤',
      badgeText: '哼！',
      bgStart: Color(0xFFFFEFEF),
      bgEnd: Color(0xFFFFC9C9),
      ringColor: Color(0xFFEF4444),
    ),
    CompanionStickerOption(
      id: 'heart_spark',
      label: '心动满格',
      emoji: '💖',
      badgeText: '超喜欢',
      bgStart: Color(0xFFFFEBF6),
      bgEnd: Color(0xFFFFC2E2),
      ringColor: Color(0xFFEC4899),
    ),
    CompanionStickerOption(
      id: 'laugh_cry',
      label: '笑到打鸣',
      emoji: '🤣',
      badgeText: '哈哈哈哈',
      bgStart: Color(0xFFFFF8E1),
      bgEnd: Color(0xFFFFE082),
      ringColor: Color(0xFFF59E0B),
    ),
    CompanionStickerOption(
      id: 'sleepy_bear',
      label: '困困小熊',
      emoji: '🐻',
      badgeText: 'Zzz…',
      bgStart: Color(0xFFEDE9FE),
      bgEnd: Color(0xFFDDD6FE),
      ringColor: Color(0xFF8B5CF6),
    ),
    CompanionStickerOption(
      id: 'coffee_chill',
      label: '摸鱼喝茶',
      emoji: '🧋',
      badgeText: '吨吨吨',
      bgStart: Color(0xFFFEF3C7),
      bgEnd: Color(0xFFFDE68A),
      ringColor: Color(0xFFD97706),
    ),
    CompanionStickerOption(
      id: 'cheer_star',
      label: '星星眼夸夸',
      emoji: '🤩',
      badgeText: '太强了!',
      bgStart: Color(0xFFE0F2FE),
      bgEnd: Color(0xFFBAE6FD),
      ringColor: Color(0xFF0EA5E9),
    ),
    CompanionStickerOption(
      id: 'pat_head',
      label: '乖乖摸头',
      emoji: '🐰',
      badgeText: '贴贴~',
      bgStart: Color(0xFFFCE7F3),
      bgEnd: Color(0xFFFBCFE8),
      ringColor: Color(0xFFDB2777),
    ),
    CompanionStickerOption(
      id: 'hmpf_cat',
      label: '傲娇抱手',
      emoji: '😼',
      badgeText: '才没有呢',
      bgStart: Color(0xFFF3E8FF),
      bgEnd: Color(0xFFE9D5FF),
      ringColor: Color(0xFF9333EA),
    ),
    CompanionStickerOption(
      id: 'goodnight_moon',
      label: '晚安好梦',
      emoji: '🌙',
      badgeText: '晚安~',
      bgStart: Color(0xFFE0E7FF),
      bgEnd: Color(0xFFC7D2FE),
      ringColor: Color(0xFF4F46E5),
    ),
    CompanionStickerOption(
      id: 'hug_warm',
      label: '大力抱抱',
      emoji: '🧸',
      badgeText: '抱紧!',
      bgStart: Color(0xFFDCFCE7),
      bgEnd: Color(0xFFBBF7D0),
      ringColor: Color(0xFF10B981),
    ),
    CompanionStickerOption(
      id: 'hug_cat',
      label: '抱抱猫猫',
      emoji: '🐱',
      badgeText: '蹭蹭~',
      bgStart: Color(0xFFFFF1F2),
      bgEnd: Color(0xFFFFE4E6),
      ringColor: Color(0xFFF43F5E),
    ),
    CompanionStickerOption(
      id: 'blush_shy',
      label: '脸红害羞',
      emoji: '😳',
      badgeText: '呜哇…',
      bgStart: Color(0xFFFFE4E6),
      bgEnd: Color(0xFFFECDD3),
      ringColor: Color(0xFFE11D48),
    ),
    CompanionStickerOption(
      id: 'cheers_milk_tea',
      label: '干杯奶茶',
      emoji: '🧋',
      badgeText: '干杯!',
      bgStart: Color(0xFFFEF3C7),
      bgEnd: Color(0xFFFDE68A),
      ringColor: Color(0xFFD97706),
    ),
    CompanionStickerOption(
      id: 'sleepy_yawn',
      label: '哈欠困困',
      emoji: '🥱',
      badgeText: '好困…',
      bgStart: Color(0xFFE0E7FF),
      bgEnd: Color(0xFFC7D2FE),
      ringColor: Color(0xFF6366F1),
    ),
    CompanionStickerOption(
      id: 'sparkle_star',
      label: '闪闪发光',
      emoji: '✨',
      badgeText: 'bling!',
      bgStart: Color(0xFFFEF9C3),
      bgEnd: Color(0xFFFEF08A),
      ringColor: Color(0xFFEAB308),
    ),
    CompanionStickerOption(
      id: 'cry_tears',
      label: '泪眼汪汪',
      emoji: '🥹',
      badgeText: '感动~',
      bgStart: Color(0xFFE0F2FE),
      bgEnd: Color(0xFFBAE6FD),
      ringColor: Color(0xFF0284C7),
    ),
    CompanionStickerOption(
      id: 'love_heart',
      label: '比心贴贴',
      emoji: '🫶',
      badgeText: '喜欢你',
      bgStart: Color(0xFFFCE7F3),
      bgEnd: Color(0xFFFBCFE8),
      ringColor: Color(0xFFEC4899),
    ),
    CompanionStickerOption(
      id: 'peek_curious',
      label: '探头暗中观察',
      emoji: '👀',
      badgeText: '在干嘛',
      bgStart: Color(0xFFECFDF5),
      bgEnd: Color(0xFFD1FAE5),
      ringColor: Color(0xFF059669),
    ),
  ];

  static CompanionStickerOption byId(String id) {
    for (final s in catalog) {
      if (s.id == id) return s;
    }
    return catalog.first;
  }
}

/// 精装二次元大贴纸渲染组件（圆润白描边贴纸质感，还原竞品萌宠大表情观感）
class CompanionStickerArt extends StatefulWidget {
  const CompanionStickerArt({
    super.key,
    required this.stickerId,
    this.size = 104,
    this.onTap,
    this.enableSelfBounce = true,
  });

  final String stickerId;
  final double size;
  final VoidCallback? onTap;
  /// 是否允许在未传 [onTap] 时挂载自身轻点弹跳手势；
  /// 作为弹窗/网格内子项被外层 [InkWell] 包裹时应置为 `false`，避免抢占父级点击手势。
  final bool enableSelfBounce;

  @override
  State<CompanionStickerArt> createState() => _CompanionStickerArtState();
}

class _CompanionStickerArtState extends State<CompanionStickerArt> {
  bool _bouncing = false;

  void _triggerBounce() {
    if (!mounted) return;
    setState(() => _bouncing = true);
    Future<void>.delayed(const Duration(milliseconds: 160), () {
      if (mounted) setState(() => _bouncing = false);
    });
    widget.onTap?.call();
  }

  @override
  Widget build(BuildContext context) {
    final opt = CompanionStickerOption.byId(widget.stickerId);
    final size = widget.size;
    final art = AnimatedScale(
      scale: _bouncing ? 1.12 : 1.0,
      duration: const Duration(milliseconds: 160),
      curve: Curves.elasticOut,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [opt.bgStart, opt.bgEnd],
          ),
          borderRadius: BorderRadius.circular(size * 0.28),
          border: Border.all(color: Colors.white, width: 3.0),
          boxShadow: [
            BoxShadow(
              color: opt.ringColor.withOpacityCompat(0.28),
              blurRadius: 14,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Stack(
          alignment: Alignment.center,
          children: [
            Positioned(
              top: size * 0.10,
              child: Text(
                opt.emoji,
                style: TextStyle(fontSize: size * 0.44, height: 1.05),
              ),
            ),
            Positioned(
              bottom: size * 0.10,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacityCompat(0.92),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: opt.ringColor.withOpacityCompat(0.55),
                    width: 1.1,
                  ),
                ),
                child: Text(
                  opt.badgeText,
                  style: TextStyle(
                    fontSize: (size * 0.125).clamp(10.0, 14.0),
                    fontWeight: FontWeight.w800,
                    color: opt.ringColor,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (widget.onTap == null && !widget.enableSelfBounce) {
      return art;
    }
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _triggerBounce,
      child: art,
    );
  }
}

/// 精装送礼预设
class CompanionGiftOption {
  const CompanionGiftOption({
    required this.name,
    required this.emoji,
    required this.note,
  });

  final String name;
  final String emoji;
  final String note;

  static const List<CompanionGiftOption> catalog = [
    CompanionGiftOption(name: '草莓奶油小蛋糕', emoji: '🍰', note: '路过甜品店顺手给你带的'),
    CompanionGiftOption(name: '热焦糖拿铁', emoji: '☕', note: '趁热喝，别太累啦'),
    CompanionGiftOption(name: '红玫瑰小花束', emoji: '💐', note: '今天突然很想送你花'),
    CompanionGiftOption(name: '星海限定盲盒', emoji: '🎁', note: '猜猜里面抽到了哪一款'),
    CompanionGiftOption(name: '深夜烤串拼盘', emoji: '🍢', note: '一起吃夜宵才香嘛'),
    CompanionGiftOption(name: '软乎乎小狐狸玩偶', emoji: '🦊', note: '我不在的时候让它陪你'),
    CompanionGiftOption(name: '手作黄油曲奇', emoji: '🍪', note: '烤得刚刚好，尝尝看'),
    CompanionGiftOption(name: '星穹吊坠项链', emoji: '✨', note: '感觉跟你今天特别搭'),
  ];
}

/// 相对时间文案格式化（刚刚 / N分钟前 / N小时前 / N天前）
String formatCompanionRelativeTime(DateTime? dt) {
  if (dt == null) return '刚刚';
  final diff = DateTime.now().difference(dt.toLocal());
  if (diff.inSeconds < 60) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes}分钟前';
  if (diff.inHours < 24) return '${diff.inHours}小时前';
  if (diff.inDays < 30) return '${diff.inDays}天前';
  return '${dt.month}/${dt.day}';
}


/// 角色手机群聊成员信息
class CompanionGroupMemberModel {
  const CompanionGroupMemberModel({
    required this.characterId,
    required this.name,
    this.title = '',
    this.accentColor = const Color(0xFFFB7299),
    this.portraitUrl = '',
    this.portraitType = 'image',
    this.presetId = '',
    this.llmConfig = const <String, dynamic>{},
    this.voiceId = '',
    this.voiceReplyMode = 'occasional',
  });

  final String characterId;
  final String name;
  final String title;
  final Color accentColor;
  final String portraitUrl;
  final String portraitType;
  final String presetId;
  final Map<String, dynamic> llmConfig;
  final String voiceId;
  final String voiceReplyMode;

  factory CompanionGroupMemberModel.fromJson(
    Map<String, dynamic> json, {
    CharacterCardModel? fallbackChar,
  }) {
    return CompanionGroupMemberModel(
      characterId: (json['characterId'] ?? fallbackChar?.id ?? '').toString(),
      name: (json['name'] ?? fallbackChar?.name ?? '群友').toString(),
      title: (json['title'] ?? fallbackChar?.title ?? '').toString(),
      accentColor: json['accentHex'] != null
          ? CompanionFriendModel._parseHexColor(json['accentHex']?.toString())
          : (fallbackChar?.accentColor ?? const Color(0xFFFB7299)),
      portraitUrl: (json['portraitUrl'] ??
              fallbackChar?.avatarMediaSource ??
              fallbackChar?.portraitAssetOrUrl ??
              '')
          .toString(),
      portraitType: (json['portraitType'] ?? 'image').toString(),
      presetId: (json['presetId'] ?? '').toString(),
      llmConfig: json['llmConfig'] is Map
          ? Map<String, dynamic>.from(json['llmConfig'] as Map)
          : const <String, dynamic>{},
      voiceId: (json['voiceId'] ?? '').toString(),
      voiceReplyMode: (json['voiceReplyMode'] ?? 'occasional').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
        'characterId': characterId,
        'name': name,
        'title': title,
        'accentHex':
            '#${accentColor.toARGB32().toRadixString(16).padLeft(8, '0').substring(2)}',
        'portraitUrl': portraitUrl,
        'portraitType': portraitType,
        'presetId': presetId,
        'llmConfig': llmConfig,
        'voiceId': voiceId,
        'voiceReplyMode': voiceReplyMode,
      };
}

/// 角色手机群聊房间
class CompanionGroupModel {
  const CompanionGroupModel({
    required this.id,
    required this.name,
    this.avatarEmoji = '✨',
    this.memberIds = const <String>[],
    this.members = const <CompanionGroupMemberModel>[],
    this.lastMessagePreview = '',
    this.lastMessageAt,
    this.createdAt,
  });

  final String id;
  final String name;
  final String avatarEmoji;
  final List<String> memberIds;
  final List<CompanionGroupMemberModel> members;
  final String lastMessagePreview;
  final DateTime? lastMessageAt;
  final DateTime? createdAt;

  factory CompanionGroupModel.fromJson(
    Map<String, dynamic> json, {
    List<CharacterCardModel> allCharacters = const [],
  }) {
    DateTime? parseDt(dynamic raw) =>
        raw is String && raw.trim().isNotEmpty ? DateTime.tryParse(raw.trim()) : null;

    final rawMembers = (json['members'] as List? ?? const []).whereType<Map>();
    final parsedMembers = rawMembers.map((m) {
      final cid = (m['characterId'] ?? '').toString();
      CharacterCardModel? matched;
      for (final c in allCharacters) {
        if (c.id == cid) {
          matched = c;
          break;
        }
      }
      return CompanionGroupMemberModel.fromJson(
        Map<String, dynamic>.from(m),
        fallbackChar: matched,
      );
    }).toList();

    final rawIds = (json['memberIds'] as List? ?? const [])
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toList();

    return CompanionGroupModel(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '角色群聊').toString(),
      avatarEmoji: (json['avatarEmoji'] ?? '✨').toString(),
      memberIds: rawIds.isNotEmpty ? rawIds : parsedMembers.map((m) => m.characterId).toList(),
      members: parsedMembers,
      lastMessagePreview: (json['lastMessagePreview'] ?? '').toString(),
      lastMessageAt: parseDt(json['lastMessageAt']),
      createdAt: parseDt(json['createdAt']),
    );
  }
}

/// 角色手机群聊单条消息
class CompanionGroupMessageModel {
  const CompanionGroupMessageModel({
    required this.id,
    required this.seq,
    required this.role,
    this.speakerCharacterId = '',
    this.speakerName = '',
    this.msgType = 'text',
    required this.content,
    this.payload = const <String, dynamic>{},
    this.createdAt,
  });

  final String id;
  final int seq;
  final String role; // 'user' | 'assistant'
  final String speakerCharacterId;
  final String speakerName;
  final String msgType; // 'text' | 'sticker'
  final String content;
  final Map<String, dynamic> payload;
  final DateTime? createdAt;

  bool get isUser => role == 'user';

  bool get isVoice => msgType == 'voice';

  String get audioUrl => (payload['audioUrl'] ?? '').toString();

  int get durationSec =>
      (payload['durationSec'] as num?)?.round() ??
      ((payload['voiceSec'] as num?)?.round() ?? 4);

  String get transcript => (payload['transcript'] ?? content).toString();

  Map<String, dynamic>? get replyTo => payload['replyTo'] is Map
      ? Map<String, dynamic>.from(payload['replyTo'] as Map)
      : null;

  factory CompanionGroupMessageModel.fromJson(Map<String, dynamic> json) {
    final rawPayload = json['payload'];
    final parsedPayload = rawPayload is Map
        ? Map<String, dynamic>.from(rawPayload)
        : const <String, dynamic>{};
    return CompanionGroupMessageModel(
      id: (json['id'] ?? '').toString(),
      seq: (json['seq'] as num?)?.round() ?? 0,
      role: (json['role'] ?? 'assistant').toString(),
      speakerCharacterId: (json['speakerCharacterId'] ?? '').toString(),
      speakerName: (json['speakerName'] ?? '').toString(),
      msgType: (json['msgType'] ?? 'text').toString(),
      content: (json['content'] ?? '').toString(),
      payload: parsedPayload,
      createdAt: json['createdAt'] is String
          ? DateTime.tryParse(json['createdAt'].toString())
          : null,
    );
  }
}


/// 群聊回复策略模式
enum CompanionGroupReplyMode {
  smart('smart', '智能热闹', '单人 @ 时可带 1 人接话，未 @ 时轮流接龙'),
  strictMention('strict_mention', '严格 @', '仅被 @ 成员回复，未 @ 时由 1 位轮值主讲'),
  all('all', '全员接龙', '全员（最多 5 人）均可参与本轮接话');

  const CompanionGroupReplyMode(this.apiValue, this.label, this.description);

  final String apiValue;
  final String label;
  final String description;

  static CompanionGroupReplyMode fromApiValue(String? raw) {
    final clean = (raw ?? '').trim().toLowerCase();
    for (final mode in values) {
      if (mode.apiValue == clean) return mode;
    }
    return CompanionGroupReplyMode.smart;
  }
}
