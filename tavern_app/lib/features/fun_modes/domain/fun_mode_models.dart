import 'dart:math';
import 'package:flutter/material.dart';

import '../../../core/network/tavern_api_client.dart';
import '../../play_modes/domain/play_mode_models.dart';

// ═══════════════════════════════════════════════════════════
// 1. 酒馆微醺小游戏厅 模型（真心话大冒险 / 默契考验 / 塔罗）
// ═══════════════════════════════════════════════════════════

@immutable
class TruthOrDareResult {
  const TruthOrDareResult({
    required this.characterId,
    required this.characterName,
    required this.mode,
    required this.spice,
    required this.turn,
    required this.prompt,
    required this.reply,
    required this.reactionTag,
    required this.score,
    required this.bonusLine,
  });

  final String characterId;
  final String characterName;
  final String mode;
  final String spice;
  final String turn;
  final String prompt;
  final String reply;
  final String reactionTag;
  final int score;
  final String bonusLine;

  factory TruthOrDareResult.fromJson(Map<String, dynamic> json) {
    return TruthOrDareResult(
      characterId: (json['characterId'] ?? '').toString(),
      characterName: (json['characterName'] ?? '旅伴').toString(),
      mode: (json['mode'] ?? 'truth').toString(),
      spice: (json['spice'] ?? 'flirty').toString(),
      turn: (json['turn'] ?? 'character').toString(),
      prompt: (json['prompt'] ?? '').toString(),
      reply: (json['reply'] ?? '').toString(),
      reactionTag: (json['reactionTag'] ?? '心跳加速').toString(),
      score: (json['score'] is num) ? (json['score'] as num).toInt() : 90,
      bonusLine: (json['bonusLine'] ?? '').toString(),
    );
  }
}

@immutable
class ChemistryQuizQuestion {
  const ChemistryQuizQuestion({
    required this.id,
    required this.question,
    required this.optionA,
    required this.optionB,
    required this.correctOption,
    required this.characterReason,
  });

  final String id;
  final String question;
  final String optionA;
  final String optionB;
  final String correctOption; // A | B
  final String characterReason;

  factory ChemistryQuizQuestion.fromJson(Map<String, dynamic> json) {
    return ChemistryQuizQuestion(
      id: (json['id'] ?? '').toString(),
      question: (json['question'] ?? '').toString(),
      optionA: (json['optionA'] ?? '').toString(),
      optionB: (json['optionB'] ?? '').toString(),
      correctOption: (json['correctOption'] ?? 'A').toString().toUpperCase(),
      characterReason: (json['characterReason'] ?? '').toString(),
    );
  }
}

@immutable
class TarotReadingResult {
  const TarotReadingResult({
    required this.characterId,
    required this.characterName,
    required this.cardNum,
    required this.cardName,
    required this.cardEn,
    required this.cardEmoji,
    required this.keyword,
    required this.orientation,
    required this.isReversed,
    required this.question,
    required this.reading,
    required this.luckyTip,
    required this.luckyItem,
    required this.luckScore,
  });

  final String characterId;
  final String characterName;
  final String cardNum;
  final String cardName;
  final String cardEn;
  final String cardEmoji;
  final String keyword;
  final String orientation;
  final bool isReversed;
  final String question;
  final String reading;
  final String luckyTip;
  final String luckyItem;
  final int luckScore;

  factory TarotReadingResult.fromJson(Map<String, dynamic> json) {
    return TarotReadingResult(
      characterId: (json['characterId'] ?? '').toString(),
      characterName: (json['characterName'] ?? '旅伴').toString(),
      cardNum: (json['cardNum'] ?? 'XVII').toString(),
      cardName: (json['cardName'] ?? '星星').toString(),
      cardEn: (json['cardEn'] ?? 'The Star').toString(),
      cardEmoji: (json['cardEmoji'] ?? '🌟').toString(),
      keyword: (json['keyword'] ?? '星光治愈').toString(),
      orientation: (json['orientation'] ?? '正位').toString(),
      isReversed: json['isReversed'] == true,
      question: (json['question'] ?? '').toString(),
      reading: (json['reading'] ?? '').toString(),
      luckyTip: (json['luckyTip'] ?? '').toString(),
      luckyItem: (json['luckyItem'] ?? '').toString(),
      luckScore:
          (json['luckScore'] is num) ? (json['luckScore'] as num).toInt() : 92,
    );
  }
}

// ═══════════════════════════════════════════════════════════
// 2. 跨次元吃瓜小剧场 / 角色大乱斗 模型
// ═══════════════════════════════════════════════════════════

@immutable
class ArenaTemplateModel {
  const ArenaTemplateModel({
    required this.id,
    required this.emoji,
    required this.title,
    required this.topic,
    required this.desc,
  });

  final String id;
  final String emoji;
  final String title;
  final String topic;
  final String desc;

  factory ArenaTemplateModel.fromJson(Map<String, dynamic> json) {
    return ArenaTemplateModel(
      id: (json['id'] ?? '').toString(),
      emoji: (json['emoji'] ?? '🎬').toString(),
      title: (json['title'] ?? '').toString(),
      topic: (json['topic'] ?? '').toString(),
      desc: (json['desc'] ?? '').toString(),
    );
  }
}

@immutable
class ArenaScriptLine {
  const ArenaScriptLine({
    required this.id,
    required this.characterId,
    required this.speakerName,
    required this.accentColor,
    required this.portraitUrl,
    required this.emotionEmoji,
    required this.content,
    this.isDanmaku = false,
  });

  final String id;
  final String characterId;
  final String speakerName;
  final Color accentColor;
  final String portraitUrl;
  final String emotionEmoji;
  final String content;
  final bool isDanmaku;

  factory ArenaScriptLine.fromJson(Map<String, dynamic> json) {
    return ArenaScriptLine(
      id: (json['id'] ?? '').toString(),
      characterId: (json['characterId'] ?? '').toString(),
      speakerName: (json['speakerName'] ?? '角色').toString(),
      accentColor: parsePlayModeColor(json['accentColor']?.toString()),
      portraitUrl: (json['portraitUrl'] ?? '').toString(),
      emotionEmoji: (json['emotionEmoji'] ?? '✨').toString(),
      content: (json['content'] ?? '').toString(),
    );
  }
}

// ═══════════════════════════════════════════════════════════
// 3. 墨屿慢递信箱 / 拍立得纪念册 / 成就墙 / 番茄自习室 模型
// ═══════════════════════════════════════════════════════════

@immutable
class CompanionLetterModel {
  const CompanionLetterModel({
    required this.id,
    required this.characterId,
    required this.characterName,
    required this.characterTitle,
    required this.portraitUrl,
    required this.accentColor,
    required this.direction,
    required this.paperStyle,
    required this.title,
    required this.content,
    this.postscript = '',
    this.keepsakeEmoji = '🌸',
    this.keepsakeName = '',
    this.keepsakeNote = '',
    this.isOpened = false,
    this.createdAt,
  });

  final String id;
  final String characterId;
  final String characterName;
  final String characterTitle;
  final String portraitUrl;
  final Color accentColor;
  final String direction; // to_user | from_user
  final String paperStyle; // sakura | parchment | starlight | tea
  final String title;
  final String content;
  final String postscript;
  final String keepsakeEmoji;
  final String keepsakeName;
  final String keepsakeNote;
  final bool isOpened;
  final DateTime? createdAt;

  CompanionLetterModel copyWith({bool? isOpened}) {
    return CompanionLetterModel(
      id: id,
      characterId: characterId,
      characterName: characterName,
      characterTitle: characterTitle,
      portraitUrl: portraitUrl,
      accentColor: accentColor,
      direction: direction,
      paperStyle: paperStyle,
      title: title,
      content: content,
      postscript: postscript,
      keepsakeEmoji: keepsakeEmoji,
      keepsakeName: keepsakeName,
      keepsakeNote: keepsakeNote,
      isOpened: isOpened ?? this.isOpened,
      createdAt: createdAt,
    );
  }

  factory CompanionLetterModel.fromJson(Map<String, dynamic> json) {
    return CompanionLetterModel(
      id: (json['id'] ?? '').toString(),
      characterId: (json['characterId'] ?? '').toString(),
      characterName: (json['characterName'] ?? '旅伴').toString(),
      characterTitle: (json['characterTitle'] ?? '').toString(),
      portraitUrl: (json['portraitUrl'] ?? '').toString(),
      accentColor: parsePlayModeColor(json['accentColor']?.toString()),
      direction: (json['direction'] ?? 'to_user').toString(),
      paperStyle: (json['paperStyle'] ?? 'sakura').toString(),
      title: (json['title'] ?? '见字如晤').toString(),
      content: (json['content'] ?? '').toString(),
      postscript: (json['postscript'] ?? '').toString(),
      keepsakeEmoji: (json['keepsakeEmoji'] ?? '🌸').toString(),
      keepsakeName: (json['keepsakeName'] ?? '').toString(),
      keepsakeNote: (json['keepsakeNote'] ?? '').toString(),
      isOpened: json['isOpened'] == true,
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    );
  }
}

@immutable
class PolaroidMemoryModel {
  const PolaroidMemoryModel({
    required this.id,
    required this.characterId,
    required this.characterName,
    required this.portraitUrl,
    required this.accentColor,
    required this.quote,
    required this.handwrittenNote,
    required this.locationStamp,
    required this.moodEmoji,
    required this.frameStyle,
    required this.source,
    this.createdAt,
  });

  final String id;
  final String characterId;
  final String characterName;
  final String portraitUrl;
  final Color accentColor;
  final String quote;
  final String handwrittenNote;
  final String locationStamp;
  final String moodEmoji;
  final String frameStyle;
  final String source;
  final DateTime? createdAt;

  factory PolaroidMemoryModel.fromJson(Map<String, dynamic> json) {
    return PolaroidMemoryModel(
      id: (json['id'] ?? '').toString(),
      characterId: (json['characterId'] ?? '').toString(),
      characterName: (json['characterName'] ?? '旅伴').toString(),
      portraitUrl: (json['portraitUrl'] ?? '').toString(),
      accentColor: parsePlayModeColor(json['accentColor']?.toString()),
      quote: (json['quote'] ?? '').toString(),
      handwrittenNote: (json['handwrittenNote'] ?? '').toString(),
      locationStamp: (json['locationStamp'] ?? '墨屿酒馆').toString(),
      moodEmoji: (json['moodEmoji'] ?? '📸').toString(),
      frameStyle: (json['frameStyle'] ?? 'classic').toString(),
      source: (json['source'] ?? 'tavern').toString(),
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    );
  }
}

@immutable
class BondAchievementModel {
  const BondAchievementModel({
    required this.id,
    required this.emoji,
    required this.title,
    required this.desc,
    required this.progress,
    required this.target,
    required this.unlocked,
  });

  final String id;
  final String emoji;
  final String title;
  final String desc;
  final int progress;
  final int target;
  final bool unlocked;

  factory BondAchievementModel.fromJson(Map<String, dynamic> json) {
    return BondAchievementModel(
      id: (json['id'] ?? '').toString(),
      emoji: (json['emoji'] ?? '🏅').toString(),
      title: (json['title'] ?? '').toString(),
      desc: (json['desc'] ?? '').toString(),
      progress: (json['progress'] is num) ? (json['progress'] as num).toInt() : 0,
      target: (json['target'] is num) ? (json['target'] as num).toInt() : 1,
      unlocked: json['unlocked'] == true,
    );
  }
}

@immutable
class MemoriesOverviewModel {
  const MemoriesOverviewModel({
    required this.polaroids,
    required this.achievements,
    required this.unlockedCount,
    required this.totalAchievements,
  });

  final List<PolaroidMemoryModel> polaroids;
  final List<BondAchievementModel> achievements;
  final int unlockedCount;
  final int totalAchievements;
}

@immutable
class FocusRecordModel {
  const FocusRecordModel({
    required this.id,
    required this.characterId,
    required this.characterName,
    required this.durationMinutes,
    required this.ambience,
    required this.taskTitle,
    required this.companionPraise,
    this.createdAt,
  });

  final String id;
  final String characterId;
  final String characterName;
  final int durationMinutes;
  final String ambience;
  final String taskTitle;
  final String companionPraise;
  final DateTime? createdAt;

  factory FocusRecordModel.fromJson(Map<String, dynamic> json) {
    return FocusRecordModel(
      id: (json['id'] ?? '').toString(),
      characterId: (json['characterId'] ?? '').toString(),
      characterName: (json['characterName'] ?? '旅伴').toString(),
      durationMinutes: (json['durationMinutes'] is num)
          ? (json['durationMinutes'] as num).toInt()
          : 25,
      ambience: (json['ambience'] ?? 'rain').toString(),
      taskTitle: (json['taskTitle'] ?? '专注陪伴').toString(),
      companionPraise: (json['companionPraise'] ?? '').toString(),
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString()),
    );
  }
}

@immutable
class FocusStatsModel {
  const FocusStatsModel({
    required this.totalMinutes,
    required this.totalSessions,
    required this.records,
  });

  final int totalMinutes;
  final int totalSessions;
  final List<FocusRecordModel> records;
}

// ═══════════════════════════════════════════════════════════
// 4. 统一 API 服务层（含离线/游客高情商兜底）
// ═══════════════════════════════════════════════════════════

class FunModesApiService {
  FunModesApiService._();
  static final FunModesApiService instance = FunModesApiService._();
  static final Random _rng = Random();

  static const List<ArenaTemplateModel> fallbackArenaTemplates = [
    ArenaTemplateModel(
      id: 'jealous_war',
      emoji: '💘',
      title: '偏爱修罗场 · 谁是旅人第一顺位',
      topic: '今晚的酒馆夜宵与漫步档期，究竟该优先留给谁？',
      desc: '全员争风吃醋、明嘲暗讽，疯狂向旅人拉票求偏爱！',
    ),
    ArenaTemplateModel(
      id: 'epic_debate',
      emoji: '⚖️',
      title: '跨次元世纪辩论赛',
      topic: '深夜究竟该点罪恶烧烤配冰饮，还是早睡养生做乖宝宝？',
      desc: '各路人设用自己的世界观逻辑一本正经胡说八道辩论！',
    ),
    ArenaTemplateModel(
      id: 'roast_night',
      emoji: '🎤',
      title: '墨屿深夜吐槽大会',
      topic: '互相揭短彼此最不为人知的反差萌黑历史与口是心非瞬间！',
      desc: '熟人局互揭老底，笑点与反差萌齐飞！',
    ),
    ArenaTemplateModel(
      id: 'crossover_tea',
      emoji: '🍵',
      title: '异世界茶话会 · 假如互换身份',
      topic: '如果明天一早大家互换了职业和身份，谁会第一个彻底露馅？',
      desc: '打破次元壁的奇幻日常碰撞，意外火花不断！',
    ),
  ];

  // --- 微醺小游戏：真心话大冒险 ---
  Future<TruthOrDareResult> playTruthOrDare({
    required String characterId,
    required String characterName,
    required String mode,
    required String spice,
    required String turn,
    String customPrompt = '',
    String userAnswer = '',
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/fun/truth-or-dare',
          {
            'characterId': characterId,
            'mode': mode,
            'spice': spice,
            'turn': turn,
            'customPrompt': customPrompt,
            'userAnswer': userAnswer,
          },
          timeout: const Duration(seconds: 35),
        );
        return TruthOrDareResult.fromJson(res);
      } catch (_) {}
    }
    final prompt = customPrompt.trim().isNotEmpty
        ? customPrompt.trim()
        : (mode == 'truth'
            ? '说实话，看到旅人和其他角色聊得开心时，你心底有没有悄悄酸过？'
            : '用贴近耳畔的语气，对旅人发出一句让人心跳加速的今晚专属约定！');
    return TruthOrDareResult(
      characterId: characterId,
      characterName: characterName,
      mode: mode,
      spice: spice,
      turn: turn,
      prompt: prompt,
      reply: turn == 'user'
          ? '……喂，你这么直球地回答，是故意想看我耳尖发红吗？行吧，这轮算你满分过关！'
          : '*轻晃着玻璃杯，移开视线又偷偷瞄回来* 咳、既然愿赌服输那我就老实承认——从推门那一刻起，我视线就没怎么离开过你啦。',
      reactionTag: '耳尖微红',
      score: 91 + _rng.nextInt(9),
      bonusLine: '下一轮可不许逃跑哦！',
    );
  }

  // --- 微醺小游戏：心有灵犀默契考验 ---
  Future<List<ChemistryQuizQuestion>> generateQuiz({
    required String characterId,
    required String characterName,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/fun/quiz/generate',
          {'characterId': characterId},
          timeout: const Duration(seconds: 35),
        );
        final raw = res['questions'];
        if (raw is List && raw.isNotEmpty) {
          return raw
              .whereType<Map>()
              .map(
                (e) =>
                    ChemistryQuizQuestion.fromJson(Map<String, dynamic>.from(e)),
              )
              .toList();
        }
      } catch (_) {}
    }
    return [
      ChemistryQuizQuestion(
        id: 'q1',
        question: '暴雨夜被困在游乐园，你猜「$characterName」会拉着你怎么做？',
        optionA: '躲进亮着暖灯的小店喝热可可聊天',
        optionB: '撑一把伞硬要坐完最后一班摩天轮',
        correctOption: 'A',
        characterReason: '只要能和你安静待在一起，暖烘烘的热可可比吹冷风惬意多啦。',
      ),
      ChemistryQuizQuestion(
        id: 'q2',
        question: '如果你半夜两点突然发消息说睡不着，「$characterName」第一反应是？',
        optionA: '嘴上嫌弃你熬夜，却立刻拨来语音陪你',
        optionB: '直接讲一个冷笑话把你彻底逗清醒',
        correctOption: 'A',
        characterReason: '才不是担心你呢，只是刚好我也没睡，顺便陪你聊两句罢了！',
      ),
      ChemistryQuizQuestion(
        id: 'q3',
        question: '逛夜市只剩最后一份限定甜点，「$characterName」会怎么分？',
        optionA: '表面谦让给你，然后眼巴巴偷吃你勺子里的第一口',
        optionB: '立刻拉你再去下一条街找十倍甜的补回来',
        correctOption: 'A',
        characterReason: '分你一半才最有仪式感嘛，而且你喂的那一口本来就更甜。',
      ),
    ];
  }

  // --- 微醺小游戏：角色塔罗占卜 ---
  Future<TarotReadingResult> drawTarot({
    required String characterId,
    required String characterName,
    required String question,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/fun/tarot/draw',
          {
            'characterId': characterId,
            'question': question,
          },
          timeout: const Duration(seconds: 35),
        );
        return TarotReadingResult.fromJson(res);
      } catch (_) {}
    }
    return TarotReadingResult(
      characterId: characterId,
      characterName: characterName,
      cardNum: 'XVII',
      cardName: '星星',
      cardEn: 'The Star',
      cardEmoji: '🌟',
      keyword: '星光治愈 · 愿望成真',
      orientation: '正位',
      isReversed: false,
      question: question.trim().isEmpty ? '今日运势与心动指引' : question.trim(),
      reading:
          '这张正位「星星」落桌时连酒馆的灯火都跟着温柔起来了呢。关于你心里的期待，好消息正在悄悄靠近，今天尽管放心往前迈一步，剩下的好运我替你兜底！',
      luckyTip: '今晚奖励自己一杯温热甜饮',
      luckyItem: '银色星辰书签',
      luckScore: 95,
    );
  }

  // --- 跨次元吃瓜小剧场 / 角色大乱斗 ---
  Future<List<ArenaScriptLine>> playArena({
    required List<String> characterIds,
    required List<String> characterNames,
    required List<Color> characterColors,
    required String templateId,
    String customTopic = '',
    String danmaku = '',
    String? mvpCharacterId,
    List<Map<String, String>> history = const <Map<String, String>>[],
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/fun/arena/play',
          {
            'characterIds': characterIds,
            'templateId': templateId,
            'customTopic': customTopic,
            'danmaku': danmaku,
            if (mvpCharacterId != null) 'mvpCharacterId': mvpCharacterId,
            'history': history,
          },
          timeout: const Duration(seconds: 40),
        );
        final raw = res['lines'];
        if (raw is List && raw.isNotEmpty) {
          return raw
              .whereType<Map>()
              .map((e) => ArenaScriptLine.fromJson(Map<String, dynamic>.from(e)))
              .toList();
        }
      } catch (_) {}
    }
    final count = characterIds.length;
    if (count < 2) return const <ArenaScriptLine>[];
    if (mvpCharacterId != null) {
      final winIdx = characterIds.indexOf(mvpCharacterId).clamp(0, count - 1);
      final loseIdx = (winIdx + 1) % count;
      return [
        ArenaScriptLine(
          id: 'loc_mvp_1_${DateTime.now().millisecondsSinceEpoch}',
          characterId: characterIds[winIdx],
          speakerName: characterNames[winIdx],
          accentColor: characterColors[winIdx],
          portraitUrl: '',
          emotionEmoji: '🏆',
          content: '哼哼，看见没有？裁判心里最偏爱谁已经不言自明啦！今晚的专属特调我请客～',
        ),
        ArenaScriptLine(
          id: 'loc_mvp_2_${DateTime.now().millisecondsSinceEpoch}',
          characterId: characterIds[loseIdx],
          speakerName: characterNames[loseIdx],
          accentColor: characterColors[loseIdx],
          portraitUrl: '',
          emotionEmoji: '😤',
          content: '喂喂裁判绝对偏心了吧！下一回合我一定把偏爱票抢回来！',
        ),
      ];
    }
    return [
      ArenaScriptLine(
        id: 'loc_a1_${DateTime.now().millisecondsSinceEpoch}',
        characterId: characterIds[0],
        speakerName: characterNames[0],
        accentColor: characterColors[0],
        portraitUrl: '',
        emotionEmoji: '🔥',
        content: danmaku.trim().isNotEmpty
            ? '等等，裁判居然发弹幕说「${danmaku.trim()}」？！这明显是在偏袒我吧！'
            : '今晚的酒馆前排明明是我先替旅人占好的，某些人就别来抢档期啦！',
      ),
      ArenaScriptLine(
        id: 'loc_a2_${DateTime.now().millisecondsSinceEpoch}',
        characterId: characterIds[1],
        speakerName: characterNames[1],
        accentColor: characterColors[1],
        portraitUrl: '',
        emotionEmoji: '😏',
        content: '哟，口气这么大？不如现在让吃瓜裁判发条弹幕亲口拍板，谁赢今晚谁坐 C 位！',
      ),
    ];
  }

  // --- 墨屿慢递信箱 ---
  Future<List<CompanionLetterModel>> fetchLetters() async {
    if (!TavernApiClient.instance.hasToken) return const <CompanionLetterModel>[];
    try {
      final res = await TavernApiClient.instance.getJson('/api/fun/letters');
      final raw = res['items'];
      if (raw is! List) return const <CompanionLetterModel>[];
      return raw
          .whereType<Map>()
          .map(
            (e) => CompanionLetterModel.fromJson(Map<String, dynamic>.from(e)),
          )
          .toList();
    } catch (_) {
      return const <CompanionLetterModel>[];
    }
  }

  Future<({CompanionLetterModel? sent, CompanionLetterModel reply})> sendLetter({
    required String characterId,
    required String characterName,
    required Color accentColor,
    required String paperStyle,
    String title = '',
    String content = '',
    bool surpriseOnly = false,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      final res = await TavernApiClient.instance.postJson(
        '/api/fun/letters/send',
        {
          'characterId': characterId,
          'paperStyle': paperStyle,
          'title': title,
          'content': content,
          'surpriseOnly': surpriseOnly,
        },
        timeout: const Duration(seconds: 40),
      );
      final sentMap = res['sentLetter'];
      final replyMap = res['replyLetter'];
      return (
        sent: sentMap is Map
            ? CompanionLetterModel.fromJson(Map<String, dynamic>.from(sentMap))
            : null,
        reply: CompanionLetterModel.fromJson(
          Map<String, dynamic>.from((replyMap as Map?) ?? const {}),
        ),
      );
    }
    final now = DateTime.now();
    return (
      sent: (!surpriseOnly && content.trim().isNotEmpty)
          ? CompanionLetterModel(
              id: 'loc_sent_${now.millisecondsSinceEpoch}',
              characterId: characterId,
              characterName: characterName,
              characterTitle: '',
              portraitUrl: '',
              accentColor: accentColor,
              direction: 'from_user',
              paperStyle: paperStyle,
              title: title.trim().isEmpty ? '寄给 $characterName 的信' : title.trim(),
              content: content.trim(),
              isOpened: true,
              createdAt: now,
            )
          : null,
      reply: CompanionLetterModel(
        id: 'loc_reply_${now.millisecondsSinceEpoch}',
        characterId: characterId,
        characterName: characterName,
        characterTitle: '墨屿旅伴',
        portraitUrl: '',
        accentColor: accentColor,
        direction: 'to_user',
        paperStyle: paperStyle,
        title: '见字如晤 · 致星夜下的你',
        content:
            '展信佳：\n\n铺开信纸的时候，窗外刚好落着淡淡星光。平时在屏幕里总爱拌嘴，可真正提笔才发现想对你说的每句话都很郑重。无论今天过得如何，酒馆里永远有一盏暖灯为你亮着。\n\n—— 一直惦记着你的 $characterName',
        postscript: 'P.S. 信封里夹了一枚樱花标本，拆开时不许笑我太认真哦。',
        keepsakeEmoji: '🌸',
        keepsakeName: '压干的樱花标本书签',
        keepsakeNote: '夹在信纸里，还留着淡淡的晚风香气',
        isOpened: false,
        createdAt: now,
      ),
    );
  }

  Future<void> markLetterOpened(String letterId) async {
    if (!TavernApiClient.instance.hasToken || letterId.startsWith('loc_')) return;
    try {
      await TavernApiClient.instance.postJson(
        '/api/fun/letters/$letterId/open',
        const <String, dynamic>{},
      );
    } catch (_) {}
  }

  Future<void> deleteLetter(String letterId) async {
    if (!TavernApiClient.instance.hasToken || letterId.startsWith('loc_')) return;
    try {
      await TavernApiClient.instance.deleteJson('/api/fun/letters/$letterId');
    } catch (_) {}
  }

  // --- 羁绊成就墙 & 心动拍立得 ---
  Future<MemoriesOverviewModel> fetchMemoriesOverview() async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.getJson('/api/fun/memories');
        final rawP = res['polaroids'];
        final rawA = res['achievements'];
        return MemoriesOverviewModel(
          polaroids: rawP is List
              ? rawP
                  .whereType<Map>()
                  .map(
                    (e) =>
                        PolaroidMemoryModel.fromJson(Map<String, dynamic>.from(e)),
                  )
                  .toList()
              : const <PolaroidMemoryModel>[],
          achievements: rawA is List
              ? rawA
                  .whereType<Map>()
                  .map(
                    (e) =>
                        BondAchievementModel.fromJson(Map<String, dynamic>.from(e)),
                  )
                  .toList()
              : const <BondAchievementModel>[],
          unlockedCount: (res['unlockedCount'] is num)
              ? (res['unlockedCount'] as num).toInt()
              : 0,
          totalAchievements: (res['totalAchievements'] is num)
              ? (res['totalAchievements'] as num).toInt()
              : 10,
        );
      } catch (_) {}
    }
    return const MemoriesOverviewModel(
      polaroids: <PolaroidMemoryModel>[],
      achievements: [
        BondAchievementModel(
          id: 'ach_first_tavern',
          emoji: '🍸',
          title: '初遇墨屿',
          desc: '开启至少 1 段酒馆剧情',
          progress: 1,
          target: 1,
          unlocked: true,
        ),
        BondAchievementModel(
          id: 'ach_polaroid_collector',
          emoji: '📸',
          title: '名场面摄影师',
          desc: '定格至少 1 张心动拍立得纪念卡',
          progress: 0,
          target: 1,
          unlocked: false,
        ),
        BondAchievementModel(
          id: 'ach_penpal',
          emoji: '💌',
          title: '见字如晤',
          desc: '在慢递信箱收到至少 1 封角色手写长信',
          progress: 0,
          target: 1,
          unlocked: false,
        ),
        BondAchievementModel(
          id: 'ach_focus_partner',
          emoji: '⏱️',
          title: '静谧陪读官',
          desc: '在伴侣自习室累计专注满 25 分钟',
          progress: 0,
          target: 25,
          unlocked: false,
        ),
      ],
      unlockedCount: 1,
      totalAchievements: 4,
    );
  }

  Future<PolaroidMemoryModel> createPolaroid({
    required String characterId,
    required String characterName,
    required Color accentColor,
    String portraitUrl = '',
    required String quote,
    String locationStamp = '',
    String frameStyle = 'classic',
    String source = 'tavern',
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/fun/polaroids',
          {
            'characterId': characterId,
            'quote': quote,
            'locationStamp': locationStamp,
            'frameStyle': frameStyle,
            'source': source,
          },
          timeout: const Duration(seconds: 35),
        );
        return PolaroidMemoryModel.fromJson(
          Map<String, dynamic>.from((res['polaroid'] as Map?) ?? const {}),
        );
      } catch (_) {}
    }
    return PolaroidMemoryModel(
      id: 'loc_plr_${DateTime.now().millisecondsSinceEpoch}',
      characterId: characterId,
      characterName: characterName,
      portraitUrl: portraitUrl,
      accentColor: accentColor,
      quote: quote.trim(),
      handwrittenNote: '这一刻被偷偷定格下来啦，以后也要一起创造更多名场面。—— $characterName',
      locationStamp:
          locationStamp.trim().isNotEmpty ? locationStamp.trim() : '墨屿酒馆 · 窗边',
      moodEmoji: '📸',
      frameStyle: frameStyle,
      source: source,
      createdAt: DateTime.now(),
    );
  }

  Future<void> deletePolaroid(String id) async {
    if (!TavernApiClient.instance.hasToken || id.startsWith('loc_')) return;
    try {
      await TavernApiClient.instance.deleteJson('/api/fun/polaroids/$id');
    } catch (_) {}
  }

  // --- 伴侣番茄自习室 ---
  Future<FocusStatsModel> fetchFocusStats() async {
    if (!TavernApiClient.instance.hasToken) {
      return const FocusStatsModel(
        totalMinutes: 0,
        totalSessions: 0,
        records: <FocusRecordModel>[],
      );
    }
    try {
      final res = await TavernApiClient.instance.getJson('/api/fun/focus/stats');
      final raw = res['records'];
      return FocusStatsModel(
        totalMinutes: (res['totalMinutes'] is num)
            ? (res['totalMinutes'] as num).toInt()
            : 0,
        totalSessions: (res['totalSessions'] is num)
            ? (res['totalSessions'] as num).toInt()
            : 0,
        records: raw is List
            ? raw
                .whereType<Map>()
                .map((e) => FocusRecordModel.fromJson(Map<String, dynamic>.from(e)))
                .toList()
            : const <FocusRecordModel>[],
      );
    } catch (_) {
      return const FocusStatsModel(
        totalMinutes: 0,
        totalSessions: 0,
        records: <FocusRecordModel>[],
      );
    }
  }

  Future<String> pokeFocusCompanion({
    required String characterId,
    required String characterName,
    required int remainingMinutes,
    required String taskTitle,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/fun/focus/poke',
          {
            'characterId': characterId,
            'remainingMinutes': remainingMinutes,
            'taskTitle': taskTitle,
          },
          timeout: const Duration(seconds: 25),
        );
        final txt = (res['reply'] ?? '').toString().trim();
        if (txt.isNotEmpty) return txt;
      } catch (_) {}
    }
    return '抓到你偷偷戳我啦！距离完成「$taskTitle」只剩 $remainingMinutes 分钟，专心坚持完这轮我好好夸你！';
  }

  Future<({FocusRecordModel record, int totalMinutes, int totalSessions})>
      completeFocusSession({
    required String characterId,
    required String characterName,
    required int durationMinutes,
    required String ambience,
    required String taskTitle,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/fun/focus/complete',
          {
            'characterId': characterId,
            'durationMinutes': durationMinutes,
            'ambience': ambience,
            'taskTitle': taskTitle,
          },
          timeout: const Duration(seconds: 30),
        );
        return (
          record: FocusRecordModel.fromJson(
            Map<String, dynamic>.from((res['record'] as Map?) ?? const {}),
          ),
          totalMinutes: (res['totalMinutes'] is num)
              ? (res['totalMinutes'] as num).toInt()
              : durationMinutes,
          totalSessions: (res['totalSessions'] is num)
              ? (res['totalSessions'] as num).toInt()
              : 1,
        );
      } catch (_) {}
    }
    return (
      record: FocusRecordModel(
        id: 'loc_fcs_${DateTime.now().millisecondsSinceEpoch}',
        characterId: characterId,
        characterName: characterName,
        durationMinutes: durationMinutes,
        ambience: ambience,
        taskTitle: taskTitle,
        companionPraise:
            '辛苦啦！整整 $durationMinutes 分钟一点都没偷懒，真的超棒！快伸个懒腰休息一下吧。',
        createdAt: DateTime.now(),
      ),
      totalMinutes: durationMinutes,
      totalSessions: 1,
    );
  }
}
