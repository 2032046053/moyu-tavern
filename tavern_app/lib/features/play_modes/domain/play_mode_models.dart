import 'dart:math';
import 'package:flutter/material.dart';
import '../../../core/network/tavern_api_client.dart';

/// 将十六进制色值安全解析为 Color
Color parsePlayModeColor(String? hex, {Color fallback = const Color(0xFFFB7299)}) {
  final clean = (hex ?? '').trim().replaceFirst('#', '');
  if (clean.length == 6) {
    final val = int.tryParse('FF$clean', radix: 16);
    if (val != null) return Color(val);
  } else if (clean.length == 8) {
    final val = int.tryParse(clean, radix: 16);
    if (val != null) return Color(val);
  }
  return fallback;
}

/// 将服务端返回的相对音频路径拼装为可播放绝对 URL
String resolvePlayModeAudioUrl(String raw) {
  final clean = raw.trim();
  if (clean.isEmpty) return '';
  if (clean.startsWith('http://') || clean.startsWith('https://')) return clean;
  final base = TavernApiClient.instance.baseUrl.replaceAll(RegExp(r'/+$'), '');
  final path = clean.startsWith('/') ? clean : '/$clean';
  return '$base$path';
}

/// 格式化相对时间文案
String formatPlayRelativeTime(DateTime? dt) {
  if (dt == null) return '刚刚';
  final diff = DateTime.now().difference(dt.toLocal());
  if (diff.inSeconds < 45) return '刚刚';
  if (diff.inMinutes < 60) return '${diff.inMinutes} 分钟前';
  if (diff.inHours < 24) return '${diff.inHours} 小时前';
  if (diff.inDays < 7) return '${diff.inDays} 天前';
  final local = dt.toLocal();
  return '${local.month}月${local.day}日';
}

// ═══════════════════════════════════════════════════════════
// 1. 墨屿朋友圈 / 角色动态圈 模型
// ═══════════════════════════════════════════════════════════

@immutable
class MomentCommentModel {
  const MomentCommentModel({
    required this.id,
    required this.authorType,
    required this.authorId,
    required this.authorName,
    required this.authorAccent,
    required this.content,
    this.replyToName = '',
    this.isJealous = false,
    this.createdAt,
  });

  final String id;
  final String authorType; // user | character
  final String authorId;
  final String authorName;
  final Color authorAccent;
  final String content;
  final String replyToName;
  final bool isJealous;
  final DateTime? createdAt;

  factory MomentCommentModel.fromJson(Map<String, dynamic> json) {
    return MomentCommentModel(
      id: (json['id'] ?? '').toString(),
      authorType: (json['authorType'] ?? 'character').toString(),
      authorId: (json['authorId'] ?? '').toString(),
      authorName: (json['authorName'] ?? '好友').toString(),
      authorAccent: parsePlayModeColor(json['authorAccent']?.toString()),
      content: (json['content'] ?? '').toString(),
      replyToName: (json['replyToName'] ?? '').toString(),
      isJealous: json['isJealous'] == true,
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    );
  }
}

@immutable
class CompanionMomentModel {
  const CompanionMomentModel({
    required this.id,
    required this.characterId,
    required this.characterName,
    required this.characterTitle,
    required this.portraitUrl,
    required this.accentColor,
    required this.content,
    this.moodEmoji = '✨',
    this.locationTag = '',
    this.topicTag = '',
    this.likedByUser = false,
    this.likes = const <String>[],
    this.comments = const <MomentCommentModel>[],
    this.createdAt,
  });

  final String id;
  final String characterId;
  final String characterName;
  final String characterTitle;
  final String portraitUrl;
  final Color accentColor;
  final String content;
  final String moodEmoji;
  final String locationTag;
  final String topicTag;
  final bool likedByUser;
  final List<String> likes;
  final List<MomentCommentModel> comments;
  final DateTime? createdAt;

  CompanionMomentModel copyWith({
    bool? likedByUser,
    List<String>? likes,
    List<MomentCommentModel>? comments,
  }) {
    return CompanionMomentModel(
      id: id,
      characterId: characterId,
      characterName: characterName,
      characterTitle: characterTitle,
      portraitUrl: portraitUrl,
      accentColor: accentColor,
      content: content,
      moodEmoji: moodEmoji,
      locationTag: locationTag,
      topicTag: topicTag,
      likedByUser: likedByUser ?? this.likedByUser,
      likes: likes ?? this.likes,
      comments: comments ?? this.comments,
      createdAt: createdAt,
    );
  }

  factory CompanionMomentModel.fromJson(Map<String, dynamic> json) {
    final rawLikes = json['likes'];
    final rawComments = json['comments'];
    return CompanionMomentModel(
      id: (json['id'] ?? '').toString(),
      characterId: (json['characterId'] ?? '').toString(),
      characterName: (json['characterName'] ?? '旅伴').toString(),
      characterTitle: (json['characterTitle'] ?? '').toString(),
      portraitUrl: (json['portraitUrl'] ?? '').toString(),
      accentColor: parsePlayModeColor(json['accentColor']?.toString()),
      content: (json['content'] ?? '').toString(),
      moodEmoji: (json['moodEmoji'] ?? '✨').toString(),
      locationTag: (json['locationTag'] ?? '').toString(),
      topicTag: (json['topicTag'] ?? '').toString(),
      likedByUser: json['likedByUser'] == true,
      likes: rawLikes is List
          ? rawLikes.map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
          : const <String>[],
      comments: rawComments is List
          ? rawComments
              .whereType<Map>()
              .map((e) => MomentCommentModel.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : const <MomentCommentModel>[],
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    );
  }
}

// ═══════════════════════════════════════════════════════════
// 2. 偷看心声 & 秘密日记 & 语音电话 & 主动问候 模型
// ═══════════════════════════════════════════════════════════

@immutable
class InnerThoughtResult {
  const InnerThoughtResult({
    required this.characterId,
    required this.characterName,
    required this.emotionTag,
    required this.moodEmoji,
    required this.thought,
    required this.subtext,
    required this.heartbeat,
    this.source = 'tavern',
  });

  final String characterId;
  final String characterName;
  final String emotionTag;
  final String moodEmoji;
  final String thought;
  final String subtext;
  final int heartbeat;
  final String source;

  factory InnerThoughtResult.fromJson(Map<String, dynamic> json) {
    return InnerThoughtResult(
      characterId: (json['characterId'] ?? '').toString(),
      characterName: (json['characterName'] ?? '角色').toString(),
      emotionTag: (json['emotionTag'] ?? '嘴硬心软').toString(),
      moodEmoji: (json['moodEmoji'] ?? '💓').toString(),
      thought: (json['thought'] ?? '').toString(),
      subtext: (json['subtext'] ?? '').toString(),
      heartbeat: (json['heartbeat'] is num) ? (json['heartbeat'] as num).toInt() : 96,
      source: (json['source'] ?? 'tavern').toString(),
    );
  }
}

@immutable
class CompanionDiaryModel {
  const CompanionDiaryModel({
    required this.id,
    required this.characterId,
    required this.title,
    required this.content,
    this.moodEmoji = '🌙',
    this.secretWhisper = '',
    this.intimacySnapshot = 60,
    this.createdAt,
  });

  final String id;
  final String characterId;
  final String title;
  final String content;
  final String moodEmoji;
  final String secretWhisper;
  final int intimacySnapshot;
  final DateTime? createdAt;

  factory CompanionDiaryModel.fromJson(Map<String, dynamic> json) {
    return CompanionDiaryModel(
      id: (json['id'] ?? '').toString(),
      characterId: (json['characterId'] ?? '').toString(),
      title: (json['title'] ?? '秘密心事').toString(),
      content: (json['content'] ?? '').toString(),
      moodEmoji: (json['moodEmoji'] ?? '🌙').toString(),
      secretWhisper: (json['secretWhisper'] ?? '').toString(),
      intimacySnapshot: (json['intimacySnapshot'] is num)
          ? (json['intimacySnapshot'] as num).toInt()
          : 60,
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    );
  }
}

@immutable
class VoiceCallTurnResult {
  const VoiceCallTurnResult({
    required this.replyText,
    required this.emotion,
    required this.audioUrl,
    required this.durationSec,
    required this.voiceId,
  });

  final String replyText;
  final String emotion;
  final String audioUrl;
  final int durationSec;
  final String voiceId;

  factory VoiceCallTurnResult.fromJson(Map<String, dynamic> json) {
    return VoiceCallTurnResult(
      replyText: (json['replyText'] ?? '').toString(),
      emotion: (json['emotion'] ?? 'gentle').toString(),
      audioUrl: (json['audioUrl'] ?? '').toString(),
      durationSec: (json['durationSec'] is num)
          ? (json['durationSec'] as num).toInt()
          : 5,
      voiceId: (json['voiceId'] ?? '').toString(),
    );
  }
}

@immutable
class ProactiveGreetingModel {
  const ProactiveGreetingModel({
    required this.characterId,
    required this.characterName,
    required this.portraitUrl,
    required this.accentColor,
    required this.slotLabel,
    required this.content,
    this.createdAt,
  });

  final String characterId;
  final String characterName;
  final String portraitUrl;
  final Color accentColor;
  final String slotLabel;
  final String content;
  final DateTime? createdAt;

  factory ProactiveGreetingModel.fromJson(Map<String, dynamic> json) {
    return ProactiveGreetingModel(
      characterId: (json['characterId'] ?? '').toString(),
      characterName: (json['characterName'] ?? '旅伴').toString(),
      portraitUrl: (json['portraitUrl'] ?? '').toString(),
      accentColor: parsePlayModeColor(json['accentColor']?.toString()),
      slotLabel: (json['slotLabel'] ?? '此刻').toString(),
      content: (json['content'] ?? '').toString(),
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    );
  }
}

// ═══════════════════════════════════════════════════════════
// 3. TRPG 命运骰子 + 突发事件卡 + Galgame 分支选项 模型
// ═══════════════════════════════════════════════════════════

@immutable
class TrpgRollResult {
  const TrpgRollResult({
    required this.diceType,
    required this.attribute,
    required this.rolls,
    required this.modifier,
    required this.total,
    required this.difficulty,
    required this.tier,
    required this.badge,
    required this.formula,
    required this.promptSnippet,
  });

  final String diceType;
  final String attribute;
  final List<int> rolls;
  final int modifier;
  final int total;
  final int difficulty;
  final String tier; // critical_success | success | failure | critical_failure
  final String badge;
  final String formula;
  final String promptSnippet;

  Color get tierColor => switch (tier) {
        'critical_success' => const Color(0xFFF59E0B),
        'success' => const Color(0xFF10B981),
        'critical_failure' => const Color(0xFFEF4444),
        _ => const Color(0xFF94A3B8),
      };

  factory TrpgRollResult.fromJson(Map<String, dynamic> json) {
    final rawRolls = json['rolls'];
    return TrpgRollResult(
      diceType: (json['diceType'] ?? 'd20').toString(),
      attribute: (json['attribute'] ?? '运气').toString(),
      rolls: rawRolls is List
          ? rawRolls.map((e) => (e is num) ? e.toInt() : 1).toList()
          : const <int>[10],
      modifier: (json['modifier'] is num) ? (json['modifier'] as num).toInt() : 0,
      total: (json['total'] is num) ? (json['total'] as num).toInt() : 10,
      difficulty:
          (json['difficulty'] is num) ? (json['difficulty'] as num).toInt() : 12,
      tier: (json['tier'] ?? 'success').toString(),
      badge: (json['badge'] ?? '检定成功 ✓').toString(),
      formula: (json['formula'] ?? '').toString(),
      promptSnippet: (json['promptSnippet'] ?? '').toString(),
    );
  }
}

@immutable
class TrpgEventCardModel {
  const TrpgEventCardModel({
    required this.category,
    required this.emoji,
    required this.title,
    required this.summary,
    required this.promptSnippet,
    this.aiGenerated = false,
  });

  final String category;
  final String emoji;
  final String title;
  final String summary;
  final String promptSnippet;
  final bool aiGenerated;

  factory TrpgEventCardModel.fromJson(
    Map<String, dynamic> json, {
    bool aiGenerated = false,
  }) {
    return TrpgEventCardModel(
      category: (json['category'] ?? '突发事件').toString(),
      emoji: (json['emoji'] ?? '🃏').toString(),
      title: (json['title'] ?? '命运异变').toString(),
      summary: (json['summary'] ?? '').toString(),
      promptSnippet: (json['promptSnippet'] ?? '').toString(),
      aiGenerated: aiGenerated,
    );
  }
}

@immutable
class GalgameChoiceOption {
  const GalgameChoiceOption({
    required this.style,
    required this.emoji,
    required this.tone,
    required this.label,
    required this.content,
  });

  final String style;
  final String emoji;
  final String tone; // warm | bold | playful
  final String label;
  final String content;

  Color get toneColor => switch (tone) {
        'bold' => const Color(0xFFF59E0B),
        'playful' => const Color(0xFFA855F7),
        _ => const Color(0xFFFB7299),
      };

  factory GalgameChoiceOption.fromJson(Map<String, dynamic> json) {
    return GalgameChoiceOption(
      style: (json['style'] ?? '温柔共情').toString(),
      emoji: (json['emoji'] ?? '✨').toString(),
      tone: (json['tone'] ?? 'warm').toString(),
      label: (json['label'] ?? '').toString(),
      content: (json['content'] ?? '').toString(),
    );
  }
}

// ═══════════════════════════════════════════════════════════
// 4. 单人 AI 剧本杀 / 密室推理剧场 模型
// ═══════════════════════════════════════════════════════════

@immutable
class MysteryScenarioSummary {
  const MysteryScenarioSummary({
    required this.id,
    required this.title,
    required this.tag,
    required this.difficulty,
    required this.emoji,
    required this.synopsis,
    required this.suspectNames,
  });

  final String id;
  final String title;
  final String tag;
  final String difficulty;
  final String emoji;
  final String synopsis;
  final List<String> suspectNames;

  factory MysteryScenarioSummary.fromJson(Map<String, dynamic> json) {
    final names = json['suspectNames'];
    return MysteryScenarioSummary(
      id: (json['id'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      tag: (json['tag'] ?? '悬疑推理').toString(),
      difficulty: (json['difficulty'] ?? '★★☆').toString(),
      emoji: (json['emoji'] ?? '🔍').toString(),
      synopsis: (json['synopsis'] ?? '').toString(),
      suspectNames:
          names is List ? names.map((e) => e.toString()).toList() : const <String>[],
    );
  }
}

@immutable
class MysterySuspectModel {
  const MysterySuspectModel({
    required this.id,
    required this.name,
    required this.roleTitle,
    required this.accentColor,
    required this.portraitUrl,
    required this.publicAlibi,
    this.isCulprit,
    this.secretMotive = '',
  });

  final String id;
  final String name;
  final String roleTitle;
  final Color accentColor;
  final String portraitUrl;
  final String publicAlibi;
  final bool? isCulprit;
  final String secretMotive;

  factory MysterySuspectModel.fromJson(Map<String, dynamic> json) {
    return MysterySuspectModel(
      id: (json['id'] ?? '').toString(),
      name: (json['name'] ?? '').toString(),
      roleTitle: (json['roleTitle'] ?? '').toString(),
      accentColor: parsePlayModeColor(json['accentColor']?.toString()),
      portraitUrl: (json['portraitUrl'] ?? '').toString(),
      publicAlibi: (json['publicAlibi'] ?? '').toString(),
      isCulprit: json.containsKey('isCulprit') ? json['isCulprit'] == true : null,
      secretMotive: (json['secretMotive'] ?? '').toString(),
    );
  }
}

@immutable
class MysteryClueModel {
  const MysteryClueModel({
    required this.id,
    required this.spot,
    required this.title,
    required this.detail,
    required this.discovered,
  });

  final String id;
  final String spot;
  final String title;
  final String detail;
  final bool discovered;

  factory MysteryClueModel.fromJson(Map<String, dynamic> json) {
    return MysteryClueModel(
      id: (json['id'] ?? '').toString(),
      spot: (json['spot'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      detail: (json['detail'] ?? '').toString(),
      discovered: json['discovered'] == true,
    );
  }
}

@immutable
class MysteryMessageModel {
  const MysteryMessageModel({
    required this.id,
    required this.role,
    required this.speakerId,
    required this.speakerName,
    required this.accentColor,
    required this.content,
    this.createdAt,
  });

  final String id;
  final String role; // system | user | assistant
  final String speakerId;
  final String speakerName;
  final Color accentColor;
  final String content;
  final DateTime? createdAt;

  factory MysteryMessageModel.fromJson(Map<String, dynamic> json) {
    return MysteryMessageModel(
      id: (json['id'] ?? '').toString(),
      role: (json['role'] ?? 'assistant').toString(),
      speakerId: (json['speakerId'] ?? '').toString(),
      speakerName: (json['speakerName'] ?? '').toString(),
      accentColor: parsePlayModeColor(json['accentColor']?.toString()),
      content: (json['content'] ?? '').toString(),
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    );
  }
}

@immutable
class MysteryVerdictModel {
  const MysteryVerdictModel({
    required this.accusedId,
    required this.accusedName,
    required this.culpritId,
    required this.culpritName,
    required this.isCorrect,
    required this.rank,
    required this.rankTitle,
    required this.reasoning,
    required this.truthSummary,
  });

  final String accusedId;
  final String accusedName;
  final String culpritId;
  final String culpritName;
  final bool isCorrect;
  final String rank;
  final String rankTitle;
  final String reasoning;
  final String truthSummary;

  factory MysteryVerdictModel.fromJson(Map<String, dynamic> json) {
    return MysteryVerdictModel(
      accusedId: (json['accusedId'] ?? '').toString(),
      accusedName: (json['accusedName'] ?? '').toString(),
      culpritId: (json['culpritId'] ?? '').toString(),
      culpritName: (json['culpritName'] ?? '').toString(),
      isCorrect: json['isCorrect'] == true,
      rank: (json['rank'] ?? 'B').toString(),
      rankTitle: (json['rankTitle'] ?? '结案评定').toString(),
      reasoning: (json['reasoning'] ?? '').toString(),
      truthSummary: (json['truthSummary'] ?? '').toString(),
    );
  }
}

@immutable
class MysterySessionModel {
  const MysterySessionModel({
    required this.id,
    required this.scenarioId,
    required this.title,
    required this.synopsis,
    required this.status,
    required this.suspects,
    required this.clues,
    required this.discoveredClueCount,
    required this.totalClueCount,
    required this.publicMessages,
    required this.privateChats,
    this.verdict,
    this.updatedAt,
  });

  final String id;
  final String scenarioId;
  final String title;
  final String synopsis;
  final String status; // active | solved
  final List<MysterySuspectModel> suspects;
  final List<MysteryClueModel> clues;
  final int discoveredClueCount;
  final int totalClueCount;
  final List<MysteryMessageModel> publicMessages;
  final Map<String, List<MysteryMessageModel>> privateChats;
  final MysteryVerdictModel? verdict;
  final DateTime? updatedAt;

  bool get isSolved => status == 'solved';

  factory MysterySessionModel.fromJson(Map<String, dynamic> json) {
    final rawSuspects = json['suspects'];
    final rawClues = json['clues'];
    final rawPublic = json['publicMessages'];
    final rawPrivate = json['privateChats'];
    final rawVerdict = json['verdict'];

    final Map<String, List<MysteryMessageModel>> parsedPrivate = {};
    if (rawPrivate is Map) {
      rawPrivate.forEach((k, v) {
        if (v is List) {
          parsedPrivate[k.toString()] = v
              .whereType<Map>()
              .map((e) => MysteryMessageModel.fromJson(Map<String, dynamic>.from(e)))
              .toList();
        }
      });
    }

    MysteryVerdictModel? verdict;
    if (rawVerdict is Map && rawVerdict['rank'] != null) {
      verdict = MysteryVerdictModel.fromJson(Map<String, dynamic>.from(rawVerdict));
    }

    return MysterySessionModel(
      id: (json['id'] ?? '').toString(),
      scenarioId: (json['scenarioId'] ?? '').toString(),
      title: (json['title'] ?? '').toString(),
      synopsis: (json['synopsis'] ?? '').toString(),
      status: (json['status'] ?? 'active').toString(),
      suspects: rawSuspects is List
          ? rawSuspects
              .whereType<Map>()
              .map((e) => MysterySuspectModel.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : const <MysterySuspectModel>[],
      clues: rawClues is List
          ? rawClues
              .whereType<Map>()
              .map((e) => MysteryClueModel.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : const <MysteryClueModel>[],
      discoveredClueCount: (json['discoveredClueCount'] is num)
          ? (json['discoveredClueCount'] as num).toInt()
          : 0,
      totalClueCount: (json['totalClueCount'] is num)
          ? (json['totalClueCount'] as num).toInt()
          : 0,
      publicMessages: rawPublic is List
          ? rawPublic
              .whereType<Map>()
              .map((e) => MysteryMessageModel.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : const <MysteryMessageModel>[],
      privateChats: parsedPrivate,
      verdict: verdict,
      updatedAt: DateTime.tryParse((json['updatedAt'] ?? '').toString()),
    );
  }
}

// ═══════════════════════════════════════════════════════════
// 5. 统一 API 服务层（含游客/离线优雅兜底）
// ═══════════════════════════════════════════════════════════

class PlayModesApiService {
  PlayModesApiService._();
  static final PlayModesApiService instance = PlayModesApiService._();

  static final Random _rng = Random();

  static const List<TrpgEventCardModel> localEventCards = [
    TrpgEventCardModel(
      category: '浪漫升温',
      emoji: '🌧️',
      title: '突发雷暴 · 停电共处',
      summary: '窗外骤起倾盆大雨，室内灯光啪地一声全灭，只剩彼此近在咫尺的呼吸声与雷鸣闪电。',
      promptSnippet:
          '((🃏 突发事件卡【停电共处】：窗外骤起暴雨，灯光突然熄灭陷入一片昏暗，房间里只剩微弱的手机微光与彼此近在咫尺的呼吸。请立即承接这个突发状况继续演绎！))',
    ),
    TrpgEventCardModel(
      category: '修罗场危机',
      emoji: '📱',
      title: '误发的神秘语音消息',
      summary: '对方的手机突然震动，屏幕上弹出一条意料之外的暧昧语音或神秘来电，空气瞬间凝固。',
      promptSnippet:
          '((🃏 突发事件卡【神秘来讯】：对方手机突然亮起，一条意料之外的消息提示弹出，让现场气氛瞬间变得微妙起来。请自然展开这一突发插曲！))',
    ),
    TrpgEventCardModel(
      category: '悬疑反转',
      emoji: '🗝️',
      title: '脚边滑落的暗格信物',
      summary: '无意间碰翻了桌面摆件，一枚藏着旧照片或暗号的精致信物咕噜噜滚到脚边。',
      promptSnippet:
          '((🃏 突发事件卡【意外信物】：一只藏有旧秘密的信物意外从暗处掉落到两人脚边，揭开了一段尘封已久的过往线索。请围绕此物推进剧情！))',
    ),
    TrpgEventCardModel(
      category: '心动考验',
      emoji: '🥂',
      title: '微醺真心话契约',
      summary: '一杯度数比想象中高的特调下肚，对方眼尾微红，答应回答你一个绝对不能撒谎的问题。',
      promptSnippet:
          '((🃏 突发事件卡【微醺真心话】：气氛微醺，角色防备松动，主动定下「各自回答一个绝不撒谎的问题」的小契约。请顺势演绎！))',
    ),
    TrpgEventCardModel(
      category: '奇幻异变',
      emoji: '⏳',
      title: '三分钟时间静止',
      summary: '窗外的雨滴与街灯突然全部定格在半空，整个世界只剩下你们两个人还能自由交谈。',
      promptSnippet:
          '((🃏 突发事件卡【时间静止】：周围的一切喧嚣与雨滴忽然静止，仿佛只剩你们两人被留在三分钟的静谧时空里。请展开这段奇幻互动！))',
    ),
    TrpgEventCardModel(
      category: '日常反差',
      emoji: '🐱',
      title: '闯入现场的傲娇流浪猫',
      summary: '一只毛茸茸的异瞳小猫大摇大摆溜了进来，直接跳上膝盖撒娇，瞬间打破紧绷气氛。',
      promptSnippet:
          '((🃏 突发事件卡【意外萌客】：一只不怕生的流浪小猫突然闯入现场并蹭到两人身边，瞬间展现出角色不为人知的反差一面。请顺势描写！))',
    ),
    TrpgEventCardModel(
      category: '高甜互动',
      emoji: '🎆',
      title: '零点天台烟火',
      summary: '远方夜空毫无预兆地绽放出一整片漫天烟火，绚丽火光映亮对方微仰的侧脸。',
      promptSnippet:
          '((🃏 突发事件卡【漫天烟火】：夜空突然炸开璀璨烟火，在喧嚣绽放的瞬间，角色转头看向你，似乎有句话借着烟火声想要说出口。))',
    ),
  ];

  static const List<MysteryScenarioSummary> fallbackScenarios = [
    MysteryScenarioSummary(
      id: 'castle_ruby',
      title: '雨夜古堡 · 绯红之心失窃案',
      tag: '哥特悬疑',
      difficulty: '★★☆',
      emoji: '💎',
      synopsis:
          '暴风雨封锁了山顶古堡。晚宴停电的短短三分钟里，锁在书房玻璃展柜中的传家宝「绯红之心」不翼而飞，盗贼就在在场的三位宾客之中！',
      suspectNames: ['塞巴斯蒂安', '夜魅·卡蜜拉', '苍月·霜刃'],
    ),
    MysteryScenarioSummary(
      id: 'astral_express',
      title: '星穹夜行列车 · 零点密室失踪芯片',
      tag: '科幻推理',
      difficulty: '★★★',
      emoji: '🚄',
      synopsis:
          '穿越星云的「星穹号」夜行列车在 00:00 跃迁瞬间，1 号贵宾舱里的导航核心芯片被偷换成了假货，门禁日志暗藏蹊跷。',
      suspectNames: ['星海圣咏', '诡牌赌徒', '星穹幻喵'],
    ),
    MysteryScenarioSummary(
      id: 'sakura_letter',
      title: '樱花学园祭 · 消失的压轴蛋糕',
      tag: '轻松校园抓内鬼',
      difficulty: '★☆☆',
      emoji: '🍰',
      synopsis:
          '学园祭开场前 15 分钟，三层草莓限定蛋糕神秘消失，料理室只剩一张怪盗樱花卡片！',
      suspectNames: ['甜莓女仆', '蜜桃精灵', '圣光王子'],
    ),
  ];

  // --- 1. 墨屿朋友圈 ---
  Future<List<CompanionMomentModel>> fetchMoments() async {
    if (!TavernApiClient.instance.hasToken) return const <CompanionMomentModel>[];
    final res = await TavernApiClient.instance.getJson('/api/moments');
    final items = res['items'];
    if (items is! List) return const <CompanionMomentModel>[];
    return items
        .whereType<Map>()
        .map((e) => CompanionMomentModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<CompanionMomentModel> generateMoment({
    String? characterId,
    bool allowCrossComments = true,
    String topicHint = '',
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      return CompanionMomentModel(
        id: 'local_m_${DateTime.now().millisecondsSinceEpoch}',
        characterId: characterId ?? 'local',
        characterName: '星野 奏',
        characterTitle: '墨屿酒馆好友',
        portraitUrl: '',
        accentColor: const Color(0xFFFB7299),
        content: topicHint.trim().isNotEmpty
            ? '刚想到「${topicHint.trim()}」，嘴角就忍不住扬起来了……今晚记得来酒馆找我续摊哦！'
            : '今晚酒馆窗外的霓虹特别温柔，刚点了一杯热拿铁，某个人要是刷到这条动态记得来找我报备！',
        moodEmoji: '🌙',
        locationTag: '墨屿酒馆 · 窗边',
        topicTag: topicHint.trim().isNotEmpty ? topicHint.trim() : '深夜碎碎念',
        comments: [
          if (allowCrossComments)
            MomentCommentModel(
              id: 'local_c_1',
              authorType: 'character',
              authorId: 'guest',
              authorName: '夜魅·卡蜜拉',
              authorAccent: const Color(0xFFA855F7),
              content: '哟，这么快就开始暗戳戳点名啦？今晚的夜宵局可别把我忘了。',
              isJealous: true,
              createdAt: DateTime.now(),
            ),
        ],
        createdAt: DateTime.now(),
      );
    }
    final res = await TavernApiClient.instance.postJson(
      '/api/moments/generate',
      {
        if (characterId != null && characterId.isNotEmpty)
          'characterId': characterId,
        'allowCrossComments': allowCrossComments,
        'topicHint': topicHint.trim(),
      },
      timeout: const Duration(seconds: 40),
    );
    return CompanionMomentModel.fromJson(
      Map<String, dynamic>.from((res['moment'] as Map?) ?? const {}),
    );
  }

  Future<CompanionMomentModel> toggleMomentLike(String momentId) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/moments/$momentId/like',
      const <String, dynamic>{},
    );
    return CompanionMomentModel.fromJson(
      Map<String, dynamic>.from((res['moment'] as Map?) ?? const {}),
    );
  }

  Future<CompanionMomentModel> commentMoment(
    String momentId,
    String content, {
    bool allowCrossComments = true,
  }) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/moments/$momentId/comment',
      {
        'content': content.trim(),
        'allowCrossComments': allowCrossComments,
      },
      timeout: const Duration(seconds: 35),
    );
    return CompanionMomentModel.fromJson(
      Map<String, dynamic>.from((res['moment'] as Map?) ?? const {}),
    );
  }

  Future<void> deleteMoment(String momentId) async {
    if (!TavernApiClient.instance.hasToken) return;
    await TavernApiClient.instance.deleteJson('/api/moments/$momentId');
  }

  // --- 2. 偷看 TA 此刻心声 ---
  Future<InnerThoughtResult> peekInnerThought({
    required String characterId,
    required String characterName,
    required String messageContent,
    String recentContext = '',
    String source = 'tavern',
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      return InnerThoughtResult(
        characterId: characterId,
        characterName: characterName,
        emotionTag: '嘴硬心软',
        moodEmoji: '💓',
        thought:
            '（其实刚说出这句话的时候心跳都快漏了一拍……真希望你别发现我耳尖已经微微发烫了，可是又忍不住期待你会不会再靠近一点。）',
        subtext: '表面故作镇定，其实超级在意你此刻的反应',
        heartbeat: 88 + _rng.nextInt(26),
        source: source,
      );
    }
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/play/inner-thought',
        {
          'characterId': characterId,
          'messageContent': messageContent,
          'recentContext': recentContext,
          'source': source,
        },
        timeout: const Duration(seconds: 35),
      );
      return InnerThoughtResult.fromJson(res);
    } catch (_) {
      return InnerThoughtResult(
        characterId: characterId,
        characterName: characterName,
        emotionTag: '暗自心动',
        moodEmoji: '🫧',
        thought: '（明明想表现得从容一点，结果被你这样盯着看，脑子里刚组织好的台词一下子全乱了……）',
        subtext: '藏在话语背后的温柔小心思',
        heartbeat: 94,
        source: source,
      );
    }
  }

  // --- 3. 角色秘密日记本 ---
  Future<List<CompanionDiaryModel>> fetchDiaries(String characterId) async {
    if (!TavernApiClient.instance.hasToken) return const <CompanionDiaryModel>[];
    final res = await TavernApiClient.instance
        .getJson('/api/companions/$characterId/diaries');
    final items = res['items'];
    if (items is! List) return const <CompanionDiaryModel>[];
    return items
        .whereType<Map>()
        .map((e) => CompanionDiaryModel.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<CompanionDiaryModel> generateDiary(
    String characterId, {
    String characterName = '旅伴',
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      return CompanionDiaryModel(
        id: 'local_dry_${DateTime.now().millisecondsSinceEpoch}',
        characterId: characterId,
        title: '今晚偷偷写下的小心事',
        content:
            '刚刚合上手机之后，房间里忽然安静下来。明明嘴上说着没什么大不了，可只要想到你今天对我说的那几句话，心情还是莫名变得很柔软。希望明天也能第一时间收到你的消息。',
        moodEmoji: '🌙',
        secretWhisper: 'P.S. 这页秘密日记绝对不许被你偷看到！',
        intimacySnapshot: 72,
        createdAt: DateTime.now(),
      );
    }
    final res = await TavernApiClient.instance.postJson(
      '/api/companions/$characterId/diaries/generate',
      const <String, dynamic>{},
      timeout: const Duration(seconds: 40),
    );
    return CompanionDiaryModel.fromJson(
      Map<String, dynamic>.from((res['entry'] as Map?) ?? const {}),
    );
  }

  // --- 4. 深夜语音电话 ---
  Future<VoiceCallTurnResult> sendVoiceCallTurn({
    required String characterId,
    required String characterName,
    required String userText,
    required List<Map<String, String>> history,
    bool synthesizeAudio = true,
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      return VoiceCallTurnResult(
        replyText: '喂，听得到吗？嗯……刚听到你声音我就放心啦，今晚别太累着自己，想聊什么我都陪你慢慢听。',
        emotion: 'gentle',
        audioUrl: '',
        durationSec: 6,
        voiceId: '',
      );
    }
    final res = await TavernApiClient.instance.postJson(
      '/api/companions/$characterId/call/turn',
      {
        'userText': userText,
        'history': history,
        'synthesizeAudio': synthesizeAudio,
      },
      timeout: const Duration(seconds: 45),
    );
    return VoiceCallTurnResult.fromJson(res);
  }

  Future<String> endVoiceCall({
    required String characterId,
    required int durationSec,
    required List<Map<String, String>> transcript,
  }) async {
    final safeSec = durationSec < 1 ? 1 : durationSec;
    final mins = (safeSec ~/ 60).toString().padLeft(2, '0');
    final secs = (safeSec % 60).toString().padLeft(2, '0');
    final fallbackLabel = '$mins:$secs';
    if (!TavernApiClient.instance.hasToken) return fallbackLabel;
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/companions/$characterId/call/end',
        {
          'durationSec': safeSec,
          'transcript': transcript,
        },
      );
      return (res['durationLabel'] ?? fallbackLabel).toString();
    } catch (_) {
      return fallbackLabel;
    }
  }

  // --- 5. 伴侣按时段主动问候 ---
  Future<List<ProactiveGreetingModel>> checkProactiveGreetings({
    bool force = false,
  }) async {
    if (!TavernApiClient.instance.hasToken) {
      return const <ProactiveGreetingModel>[];
    }
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/companions/proactive-check',
        {'force': force},
        timeout: const Duration(seconds: 25),
      );
      final raw = res['greetings'];
      if (raw is! List) return const <ProactiveGreetingModel>[];
      return raw
          .whereType<Map>()
          .map(
            (e) => ProactiveGreetingModel.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList();
    } catch (_) {
      return const <ProactiveGreetingModel>[];
    }
  }

  // --- 6. TRPG 骰子 & 突发事件卡 & Galgame 分支 ---
  Future<TrpgRollResult> rollTrpgDice({
    required String diceType,
    required String attribute,
    int modifier = 0,
    int difficulty = 12,
    String actionIntent = '',
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/play/trpg/roll',
          {
            'diceType': diceType,
            'attribute': attribute,
            'modifier': modifier,
            'difficulty': difficulty,
            'actionIntent': actionIntent,
          },
        );
        return TrpgRollResult.fromJson(res);
      } catch (_) {}
    }
    // 离线/本地真实随机骰子检定兜底
    late final List<int> rolls;
    late final int total;
    late final int target;
    late final String tier;
    late final String badge;
    late final String formula;
    if (diceType == 'd100') {
      rolls = [1 + _rng.nextInt(100)];
      total = (rolls[0] - modifier).clamp(1, 100);
      target = difficulty.clamp(10, 95);
      if (rolls[0] <= 5) {
        tier = 'critical_success';
        badge = '大成功 ✨';
      } else if (rolls[0] >= 96) {
        tier = 'critical_failure';
        badge = '大失败 💥';
      } else if (total <= target) {
        tier = 'success';
        badge = '检定成功 ✓';
      } else {
        tier = 'failure';
        badge = '检定失败 ✗';
      }
      formula = '1d100=${rolls[0]} (目标≤$target)';
    } else if (diceType == '2d6') {
      rolls = [1 + _rng.nextInt(6), 1 + _rng.nextInt(6)];
      final sum = rolls[0] + rolls[1];
      total = sum + modifier;
      target = (difficulty <= 12 ? difficulty : 8).clamp(4, 12);
      if (sum == 12) {
        tier = 'critical_success';
        badge = '大成功 ✨';
      } else if (sum == 2) {
        tier = 'critical_failure';
        badge = '大失败 💥';
      } else if (total >= target) {
        tier = 'success';
        badge = '检定成功 ✓';
      } else {
        tier = 'failure';
        badge = '检定失败 ✗';
      }
      final modS = modifier == 0 ? '' : (modifier > 0 ? '+$modifier' : '$modifier');
      formula = '2d6(${rolls[0]}+${rolls[1]})$modS=$total vs DC $target';
    } else {
      rolls = [1 + _rng.nextInt(20)];
      total = rolls[0] + modifier;
      target = difficulty.clamp(5, 25);
      if (rolls[0] == 20) {
        tier = 'critical_success';
        badge = '大成功 ✨';
      } else if (rolls[0] == 1) {
        tier = 'critical_failure';
        badge = '大失败 💥';
      } else if (total >= target) {
        tier = 'success';
        badge = '检定成功 ✓';
      } else {
        tier = 'failure';
        badge = '检定失败 ✗';
      }
      final modS = modifier == 0 ? '' : (modifier > 0 ? '+$modifier' : '$modifier');
      formula = '1d20(${rolls[0]})$modS=$total vs DC $target';
    }
    final intent = actionIntent.trim().isNotEmpty
        ? actionIntent.trim()
        : '尝试进行一次「$attribute」行动';
    final direction = switch (tier) {
      'critical_success' => '请严格按【大成功】演绎：行动惊艳超常完成，触发额外惊喜收获或强烈心动反转！',
      'success' => '请严格按【检定成功】演绎：行动顺利达成预期效果，推进剧情发展。',
      'critical_failure' => '请严格按【大失败】演绎：行动彻底翻车引发啼笑皆非的社死现场或危机反转！',
      _ => '请严格按【检定失败】演绎：行动受挫或出现小失误，留下戏剧张力与补救空间。',
    };
    return TrpgRollResult(
      diceType: diceType,
      attribute: attribute,
      rolls: rolls,
      modifier: modifier,
      total: total,
      difficulty: target,
      tier: tier,
      badge: badge,
      formula: formula,
      promptSnippet: '*$intent*\n((🎲 命运骰子【$attribute】$formula → $badge。$direction))',
    );
  }

  Future<TrpgEventCardModel> drawEventCard({
    String? characterId,
    String recentContext = '',
    bool useAi = false,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/play/trpg/event-card',
          {
            if (characterId != null && characterId.isNotEmpty)
              'characterId': characterId,
            'recentContext': recentContext,
            'useAi': useAi,
          },
          timeout: const Duration(seconds: 35),
        );
        final cardMap = res['card'];
        if (cardMap is Map) {
          return TrpgEventCardModel.fromJson(
            Map<String, dynamic>.from(cardMap),
            aiGenerated: res['aiGenerated'] == true,
          );
        }
      } catch (_) {}
    }
    return localEventCards[_rng.nextInt(localEventCards.length)];
  }

  Future<List<GalgameChoiceOption>> fetchGalgameChoices({
    required String characterId,
    required String characterName,
    String latestAssistantText = '',
  }) async {
    final fallback = [
      GalgameChoiceOption(
        style: '温柔共情',
        emoji: '🌸',
        tone: 'warm',
        label: '轻声安抚，顺势拉近距离',
        content: '*轻轻向前走近半步，语气温柔地看着$characterName* 「别想太多，有我在你身边呢。」',
      ),
      GalgameChoiceOption(
        style: '主动推进',
        emoji: '⚡',
        tone: 'bold',
        label: '直球追问，推动关键剧情',
        content: '*直视着$characterName的眼睛，微微扬眉* 「既然说到这里了，不如把你真正想说的事告诉我？」',
      ),
      GalgameChoiceOption(
        style: '反差整活',
        emoji: '✨',
        tone: 'playful',
        label: '故意打趣，逗出反差反应',
        content: '*故意拖长尾音笑了笑，顺手递过一杯热饮* 「怎么感觉某人嘴上很镇定，耳朵却悄悄红了？」',
      ),
    ];
    if (!TavernApiClient.instance.hasToken) return fallback;
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/play/galgame/choices',
        {
          'characterId': characterId,
          'latestAssistantText': latestAssistantText,
        },
        timeout: const Duration(seconds: 30),
      );
      final raw = res['choices'];
      if (raw is List && raw.isNotEmpty) {
        return raw
            .whereType<Map>()
            .map((e) => GalgameChoiceOption.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    } catch (_) {}
    return fallback;
  }

  // --- 7. 单人 AI 剧本杀 ---
  Future<List<MysteryScenarioSummary>> fetchMysteryScenarios() async {
    if (!TavernApiClient.instance.hasToken) return fallbackScenarios;
    try {
      final res = await TavernApiClient.instance.getJson('/api/mystery/scenarios');
      final items = res['items'];
      if (items is List && items.isNotEmpty) {
        return items
            .whereType<Map>()
            .map(
              (e) => MysteryScenarioSummary.fromJson(Map<String, dynamic>.from(e)),
            )
            .toList();
      }
    } catch (_) {}
    return fallbackScenarios;
  }

  Future<List<MysterySessionModel>> fetchMysterySessions() async {
    if (!TavernApiClient.instance.hasToken) return const <MysterySessionModel>[];
    try {
      final res = await TavernApiClient.instance.getJson('/api/mystery/sessions');
      final items = res['items'];
      if (items is! List) return const <MysterySessionModel>[];
      return items
          .whereType<Map>()
          .map((e) => MysterySessionModel.fromJson(Map<String, dynamic>.from(e)))
          .toList();
    } catch (_) {
      return const <MysterySessionModel>[];
    }
  }

  Future<MysterySessionModel> createMysterySession({
    required String scenarioId,
    List<String> customCharacterIds = const <String>[],
    String customTheme = '',
  }) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/mystery/sessions',
      {
        'scenarioId': scenarioId,
        'customCharacterIds': customCharacterIds,
        'customTheme': customTheme,
      },
    );
    return MysterySessionModel.fromJson(
      Map<String, dynamic>.from((res['session'] as Map?) ?? const {}),
    );
  }

  Future<MysterySessionModel> sendMysteryPublicChat({
    required String sessionId,
    required String content,
    String? targetSuspectId,
  }) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/mystery/sessions/$sessionId/public-chat',
      {
        'content': content.trim(),
        if (targetSuspectId != null && targetSuspectId.isNotEmpty)
          'targetSuspectId': targetSuspectId,
      },
      timeout: const Duration(seconds: 45),
    );
    return MysterySessionModel.fromJson(
      Map<String, dynamic>.from((res['session'] as Map?) ?? const {}),
    );
  }

  Future<MysterySessionModel> sendMysteryPrivateChat({
    required String sessionId,
    required String suspectId,
    required String content,
  }) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/mystery/sessions/$sessionId/private-chat',
      {
        'suspectId': suspectId,
        'content': content.trim(),
      },
      timeout: const Duration(seconds: 40),
    );
    return MysterySessionModel.fromJson(
      Map<String, dynamic>.from((res['session'] as Map?) ?? const {}),
    );
  }

  Future<MysterySessionModel> investigateMysteryClue({
    required String sessionId,
    String? clueId,
  }) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/mystery/sessions/$sessionId/investigate',
      {
        if (clueId != null && clueId.isNotEmpty) 'clueId': clueId,
      },
    );
    return MysterySessionModel.fromJson(
      Map<String, dynamic>.from((res['session'] as Map?) ?? const {}),
    );
  }

  Future<MysterySessionModel> accuseMysterySuspect({
    required String sessionId,
    required String suspectId,
    required String reasoning,
  }) async {
    final res = await TavernApiClient.instance.postJson(
      '/api/mystery/sessions/$sessionId/accuse',
      {
        'suspectId': suspectId,
        'reasoning': reasoning.trim(),
      },
    );
    return MysterySessionModel.fromJson(
      Map<String, dynamic>.from((res['session'] as Map?) ?? const {}),
    );
  }

  Future<void> deleteMysterySession(String sessionId) async {
    if (!TavernApiClient.instance.hasToken) return;
    await TavernApiClient.instance.deleteJson('/api/mystery/sessions/$sessionId');
  }
}
