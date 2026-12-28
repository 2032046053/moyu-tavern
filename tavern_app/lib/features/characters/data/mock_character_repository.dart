import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/audio/character_tts_service.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../worldbook/domain/worldbook_package.dart';
import '../../worldbook/presentation/worldbook_controller.dart';
import '../domain/character.dart';
import '../domain/portrait_media.dart';

/// 角色卡导入结果（同步携带后端自动入库的配套世界书、角色正则、脚本与 MVU 状态栏摘要）
@immutable
class CharacterCardImportResult {
  const CharacterCardImportResult({
    required this.character,
    this.worldbookId,
    this.worldbookTitle,
    this.worldbookEntries = 0,
    this.importedRegexCount = 0,
    this.importedScriptCount = 0,
    this.hasMvu = false,
    this.hasFrontendStatusBar = false,
    this.scriptButtons = const <String>[],
  });

  final CharacterCardModel character;
  final String? worldbookId;
  final String? worldbookTitle;
  final int worldbookEntries;
  final int importedRegexCount;
  final int importedScriptCount;
  final bool hasMvu;
  final bool hasFrontendStatusBar;
  final List<String> scriptButtons;

  bool get hasCompanionWorldbook =>
      worldbookEntries > 0 && (worldbookTitle?.trim().isNotEmpty ?? false);

  bool get hasBundledExtensions =>
      hasCompanionWorldbook ||
      importedRegexCount > 0 ||
      importedScriptCount > 0 ||
      hasMvu ||
      hasFrontendStatusBar;

  String buildImportSummary(String characterName) {
    final parts = <String>[];
    if (hasCompanionWorldbook) {
      parts.add('配套世界书《$worldbookTitle》（$worldbookEntries 条）');
    } else if (worldbookEntries > 0) {
      parts.add('世界书 $worldbookEntries 条');
    }
    if (importedRegexCount > 0) {
      parts.add('角色正则 $importedRegexCount 条');
    }
    if (importedScriptCount > 0) {
      parts.add('卡内脚本 $importedScriptCount 个');
    }
    if (hasMvu || hasFrontendStatusBar) {
      parts.add('状态栏/变量引擎已就绪');
    }
    if (parts.isEmpty) {
      return '已成功导入角色卡「$characterName」，已同步至酒馆书架';
    }
    return '已成功导入角色卡「$characterName」：${parts.join(' | ')}';
  }
}

Color parseHexColor(String hex, {Color fallback = const Color(0xFFFB7299)}) {
  final cleaned = hex.trim().replaceFirst('#', '');
  if (cleaned.length == 6) {
    final val = int.tryParse('FF$cleaned', radix: 16);
    if (val != null) return Color(val);
  } else if (cleaned.length == 8) {
    final val = int.tryParse(cleaned, radix: 16);
    if (val != null) return Color(val);
  }
  return fallback;
}

String colorToHex(Color c) {
  final r = ((c.r * 255.0).round() & 0xff).toRadixString(16).padLeft(2, '0');
  final g = ((c.g * 255.0).round() & 0xff).toRadixString(16).padLeft(2, '0');
  final b = ((c.b * 255.0).round() & 0xff).toRadixString(16).padLeft(2, '0');
  return '#${r.toUpperCase()}${g.toUpperCase()}${b.toUpperCase()}';
}

const List<CharacterCardModel> _defaultCharacters = [
  CharacterCardModel(
    id: 'char_seraphina',
    name: '塞拉菲娜',
    title: '星渊观测塔 · 失眠占星师',
    tagline: '「星轨今夜偏了三度……你也是被失眠赶来塔顶的人吗？」',
    tags: ['奇幻', '慢热', '长文RP', '状态栏'],
    openingMessage:
        '*夜风穿过半敞的彩绘穹顶，星图仪发出极轻的黄铜齿轮咬合声。她没有回头，指尖正悬在一颗微弱颤动的蓝色星尘上方，银白长发在月光里微微浮起。*\n\n'
        '「你迟到了七分钟，{{user}}。」\n\n'
        '*塞拉菲娜这才缓缓侧过脸，琥珀色的瞳孔倒映着流动的星环，唇角牵起一丝似笑非笑的弧度。*\n\n'
        '「不过没关系，今晚的星象原本就乱得一团糟。先坐吧——要热红茶，还是直接听一个不太妙的预言？」',
    systemPersona: '星渊观测塔的首席占星师，外表清冷疏离，实则对深夜来访的旅人抱有温柔的好奇。',
    initialLocation: '星渊观测塔 · 顶层露台',
    initialAffinity: 62,
    themeColors: [
      Color(0xFF1F163D),
      Color(0xFF392363),
      Color(0xFF12182D),
    ],
    accentColor: Color(0xFFB39DFF),
    lorebookCount: 14,
    lastMessagePreview: '要热红茶，还是直接听一个不太妙的预言？',
    lastActiveLabel: '刚刚',
    portraitAssetOrUrl: TavernPortraitImage.seraphinaPortrait,
  ),
  CharacterCardModel(
    id: 'char_kuroha',
    name: '黑羽 凛',
    title: '霓虹雨夜 · 地下情报屋店主',
    tagline: '「消息明码标价。至于我的心情？那要看你带了什么故事来换。」',
    tags: ['赛博', '悬疑', '都市', '双人剧情'],
    openingMessage:
        '*雨点密密麻麻地敲在霓虹灯管上，招牌的粉蓝光晕透过百叶窗，在吧台表面切出一道道晃动的亮斑。她单手转着一枚旧铜币，听见风铃响起，眼皮都没抬。*\n\n'
        '「打烊前十分钟踩点进门——{{user}}，你最好真的有值钱的委托。」\n\n'
        '*她将一只装满冰块的玻璃杯推到你面前，抬眸打量了你两秒，忽然轻笑了一声。*\n\n'
        '「浑身湿透了啊。行吧，算我请你的。说吧，今晚想查谁的底？」',
    systemPersona: '经营着雨夜霓虹巷底情报酒馆的神秘店主，嘴硬心软，消息灵通。',
    initialLocation: '地下情报酒馆 · 吧台前',
    initialAffinity: 55,
    themeColors: [
      Color(0xFF111C2F),
      Color(0xFF2B1C3D),
      Color(0xFF0A121F),
    ],
    accentColor: Color(0xFFFF7EB6),
    lorebookCount: 9,
    lastMessagePreview: '浑身湿透了啊。说吧，今晚想查谁的底？',
    lastActiveLabel: '2 小时前',
    portraitAssetOrUrl: TavernPortraitImage.kurohaPortrait,
  ),
  CharacterCardModel(
    id: 'char_linwan',
    name: '林晚照',
    title: '旧书巷 · 深夜茶馆掌柜',
    tagline: '「外头起雾了，先喝盏热乌龙，把没讲完的旧事慢慢理顺。」',
    tags: ['日常', '治愈', '古风'],
    openingMessage:
        '*檐下灯笼被晚风吹得轻晃，屋内炭炉上的陶壶正冒着细白水汽。林晚照将最后一本线装书合拢放好，起身替你掀开了门帘。*\n\n'
        '「我就猜到{{user}}今晚还会顺路过来。」\n\n'
        '*她动作利落地温杯注水，茶香瞬间散了满屋。*\n\n'
        '「别站着了，炭火刚旺。今天城里又听见什么新鲜事了？」',
    systemPersona: '旧书巷尽头茶酒馆的温婉掌柜，通透从容，总能从细节里猜中客人的心事。',
    initialLocation: '旧书巷茶酒馆 · 炭炉旁',
    initialAffinity: 70,
    themeColors: [
      Color(0xFF2B1E19),
      Color(0xFF4A2E25),
      Color(0xFF181210),
    ],
    accentColor: Color(0xFFF3B57A),
    lorebookCount: 6,
    lastMessagePreview: '今天城里又听见什么新鲜事了？',
    lastActiveLabel: '昨天',
    portraitAssetOrUrl: TavernPortraitImage.linwanPortrait,
  ),
];

/// 动态酒馆/角色列表状态（已对接 https://tavern.moyubooks.icu 云端持久化）
class CharacterListNotifier extends Notifier<List<CharacterCardModel>> {
  @override
  List<CharacterCardModel> build() => _defaultCharacters;

  int _revision = 0;

  void reset() {
    _revision++;
    state = _defaultCharacters;
  }

  CharacterCardModel _readSavedCard(Map<String, dynamic> res, {String? id}) {
    final json = res['character'];
    if (json is! Map<String, dynamic> ||
        (json['id'] ?? '').toString().trim().isEmpty ||
        (id != null && json['id'] != id)) {
      throw const ApiException('服务器未返回有效的角色卡数据');
    }
    final saved = fromServerJson(json);
    _revision++;
    return saved;
  }

  static CharacterCardModel fromServerJson(Map<String, dynamic> j) {
    final rawTags = j['tags'];
    final tags = rawTags is List
        ? rawTags.map((e) => e.toString()).toList()
        : <String>['酒馆'];

    final rawColors = j['themeColors'];
    final themeColors = rawColors is List && rawColors.length >= 2
        ? rawColors.map((c) => parseHexColor(c.toString())).toList()
        : const [Color(0xFF1F163D), Color(0xFF392363), Color(0xFF12182D)];

    var portrait = TavernPortraitImage.normalizeBuiltInAsset(
      (j['portraitUrl'] ?? '').toString().trim(),
    );
    final rawMeta = j['portraitMeta'] is Map<String, dynamic>
        ? j['portraitMeta'] as Map<String, dynamic>
        : null;
    var portraitMeta = PortraitMediaMeta.fromJson(rawMeta);
    final staticPoster = TavernPortraitImage.staticPosterForBuiltInAsset(portrait);
    var portraitType = PortraitMediaTypeExt.fromApiValue(
      j['portraitType']?.toString(),
      fallbackUrl: portraitMeta.modelJsonUrl.isNotEmpty
          ? portraitMeta.modelJsonUrl
          : (portraitMeta.mediaUrl.isNotEmpty ? portraitMeta.mediaUrl : portrait),
    );
    // 历史库中「星野 奏」等使用 sakura_banner.jpg 的角色自动升级为动态 WebP，并保留静态封面供头像复用
    if (portrait == TavernPortraitImage.sakuraBannerAnimated &&
        portraitType == PortraitMediaType.image) {
      portraitType = PortraitMediaType.animatedImage;
      if (portraitMeta.isEmpty) {
        portraitMeta = PortraitMediaMeta(
          mediaUrl: portrait,
          posterUrl: staticPoster ?? '',
          format: 'webp',
          loop: true,
        );
      }
    }
    if (portrait.startsWith('/uploads/')) {
      portrait = '${TavernApiClient.instance.baseUrl}$portrait';
    } else if (portrait.isEmpty && portraitType == PortraitMediaType.image) {
      portrait = TavernPortraitImage.seraphinaPortrait;
    }

    final tagline = (j['tagline'] ?? '').toString();
    final rawAlts = j['alternateGreetings'];
    final altGreetings = rawAlts is List
        ? rawAlts
            .map((e) => e?.toString().trim() ?? '')
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    return CharacterCardModel(
      id: (j['id'] ?? '').toString(),
      name: (j['name'] ?? '无名角色').toString(),
      title: (j['title'] ?? '专属酒馆主理人').toString(),
      tagline: tagline,
      tags: tags,
      openingMessage: (j['openingMessage'] ?? '').toString(),
      alternateGreetings: altGreetings,
      themeColors: themeColors,
      accentColor: parseHexColor((j['accentHex'] ?? '#FB7299').toString()),
      lorebookCount: (j['lorebookCount'] as num?)?.toInt() ?? 2,
      lastMessagePreview: tagline,
      lastActiveLabel: j['isCustom'] == true ? '云端自建' : '官方精选',
      systemPersona: (j['systemPersona'] ?? '').toString(),
      initialLocation: (j['initialLocation'] ?? '酒馆内室').toString(),
      initialAffinity: (j['initialAffinity'] as num?)?.toInt() ?? 60,
      enableStatusBar: j['enableStatusBar'] != false,
      isCustom: j['isCustom'] == true,
      portraitAssetOrUrl: portrait,
      portraitType: portraitType,
      portraitMeta: portraitMeta,
      voiceConfig: CharacterVoiceConfig.fromJson(
        j['voiceConfig'] is Map<String, dynamic>
            ? j['voiceConfig'] as Map<String, dynamic>
            : null,
      ),
    );
  }

  Future<void> syncFromServer() async {
    if (!TavernApiClient.instance.hasToken) return;
    final revision = ++_revision;
    try {
      final res = await TavernApiClient.instance.getJson('/api/characters');
      if (revision != _revision) return;
      final list = res['characters'];
      if (list is List) {
        state = list
            .whereType<Map<String, dynamic>>()
            .map(fromServerJson)
            .toList();
      }
    } catch (_) {}
  }

  /// 直接上传 PNG / JSON / CHARX 角色卡文件至后端解析，自动提取配套世界书并同步世界书库状态
  Future<CharacterCardImportResult> importCharacterCardFileWithResult(
    Uint8List bytes, {
    required String filename,
  }) async {
    final res = await TavernApiClient.instance.importCharacterCardBytes(
      bytes,
      filename: filename,
    );
    final created = _readSavedCard(res);
    state = [
      created,
      ...state.where((c) => c.id != created.id),
    ];

    final rawWb = res['worldbook'];
    String? wbId;
    String? wbTitle;
    var wbEntries = (res['importedWorldbookEntries'] as num?)?.toInt() ?? 0;
    if (rawWb is Map<String, dynamic>) {
      wbId = rawWb['id']?.toString();
      wbTitle = rawWb['title']?.toString();
      if (wbEntries <= 0) {
        wbEntries = (rawWb['entriesCount'] as num?)?.toInt() ??
            (rawWb['entries'] is List ? (rawWb['entries'] as List).length : 0);
      }
      ref.read(worldbookLibraryProvider.notifier).upsertServerWorldbook(rawWb);
    }
    if (wbEntries > 0 || rawWb is Map<String, dynamic>) {
      await ref.read(worldbookLibraryProvider.notifier).syncFromServer();
    }
    final rawButtons = res['scriptButtons'];
    final buttonNames = rawButtons is List
        ? rawButtons
            .whereType<Map>()
            .map((e) => (e['name'] ?? '').toString().trim())
            .where((e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    return CharacterCardImportResult(
      character: created,
      worldbookId: wbId,
      worldbookTitle: wbTitle,
      worldbookEntries: wbEntries,
      importedRegexCount: (res['importedRegexCount'] as num?)?.toInt() ?? 0,
      importedScriptCount: (res['importedScriptCount'] as num?)?.toInt() ?? 0,
      hasMvu: res['hasMvu'] == true,
      hasFrontendStatusBar: res['hasFrontendStatusBar'] == true,
      scriptButtons: buttonNames,
    );
  }

  /// 直接上传 PNG / JSON / CHARX 角色卡文件至后端解析（兼容旧调用签名）
  Future<CharacterCardModel> importCharacterCardFile(
    Uint8List bytes, {
    required String filename,
  }) async {
    final result = await importCharacterCardFileWithResult(
      bytes,
      filename: filename,
    );
    return result.character;
  }

  Future<CharacterCardModel> addCustomTavern(
    CharacterCardModel card, {
    List<WorldbookEntryModel>? embeddedLorebook,
    String? embeddedLorebookTitle,
    String? embeddedLorebookSummary,
    String? rawCardJson,
  }) async {
    final hasEmbedded =
        (embeddedLorebook != null && embeddedLorebook.isNotEmpty) ||
            (rawCardJson != null && rawCardJson.trim().isNotEmpty);
    if (TavernApiClient.instance.hasToken) {
      final res =
          await TavernApiClient.instance.postJson('/api/characters', {
        'name': card.name,
        'title': card.title,
        'tagline': card.tagline,
        'tags': card.tags,
        'systemPersona': card.systemPersona,
        'openingMessage': card.openingMessage,
        'alternateGreetings': card.alternateGreetings,
        'initialLocation': card.initialLocation,
        'initialAffinity': card.initialAffinity,
        'enableStatusBar': card.enableStatusBar,
        'accentHex': colorToHex(card.accentColor),
        'themeColors': card.themeColors.map(colorToHex).toList(),
        'portraitUrl': card.portraitAssetOrUrl ?? '',
        'portraitType': card.effectivePortraitType.apiValue,
        'portraitMeta': card.portraitMeta.toJson(),
        'voiceConfig': card.effectiveVoiceConfig.toJson(),
        if (embeddedLorebook != null && embeddedLorebook.isNotEmpty)
          'embeddedLorebook': embeddedLorebook
              .map(
                (e) => {
                  'id': e.id,
                  'title': e.title,
                  'keywords': e.keywords,
                  'secondaryKeywords': e.secondaryKeywords,
                  'selectiveLogic': e.selectiveLogic,
                  'content': e.content,
                  'isConstant': e.isConstant,
                  'order': e.order,
                  'enabled': e.enabled,
                },
              )
              .toList(),
        if (embeddedLorebookTitle != null &&
            embeddedLorebookTitle.trim().isNotEmpty)
          'embeddedLorebookTitle': embeddedLorebookTitle.trim(),
        if (embeddedLorebookSummary != null &&
            embeddedLorebookSummary.trim().isNotEmpty)
          'embeddedLorebookSummary': embeddedLorebookSummary.trim(),
        if (rawCardJson != null && rawCardJson.trim().isNotEmpty)
          'rawCardJson': rawCardJson.trim(),
      });
      final created = _readSavedCard(res);
      state = [created, ...state.where((c) => c.id != created.id)];
      final rawWb = res['worldbook'];
      if (rawWb is Map<String, dynamic>) {
        ref.read(worldbookLibraryProvider.notifier).upsertServerWorldbook(rawWb);
      }
      if (hasEmbedded || rawWb is Map<String, dynamic>) {
        await ref.read(worldbookLibraryProvider.notifier).syncFromServer();
      }
      return created;
    }

    state = [card, ...state];
    if (embeddedLorebook != null && embeddedLorebook.isNotEmpty) {
      final userId = ref.read(authControllerProvider).user?.id ?? 'u_guest';
      await ref.read(worldbookLibraryProvider.notifier).importPersonalWorldbook(
            userId: userId,
            title: (embeddedLorebookTitle ?? '').trim().isNotEmpty
                ? embeddedLorebookTitle!.trim()
                : '${card.name} · 配套世界书',
            summary: (embeddedLorebookSummary ?? '').trim().isNotEmpty
                ? embeddedLorebookSummary!.trim()
                : '随角色卡「${card.name}」自动导入的配套世界书，共 ${embeddedLorebook.length} 条设定词条。',
            entries: embeddedLorebook,
          );
    }
    return card;
  }

  Future<CharacterCardModel> updateCustomTavern(CharacterCardModel card) async {
    if (TavernApiClient.instance.hasToken) {
      final res = await TavernApiClient.instance.patchJson(
        '/api/characters/${card.id}',
        {
          'name': card.name,
          'title': card.title,
          'tagline': card.tagline,
          'tags': card.tags,
          'systemPersona': card.systemPersona,
          'openingMessage': card.openingMessage,
          'alternateGreetings': card.alternateGreetings,
          'initialLocation': card.initialLocation,
          'initialAffinity': card.initialAffinity,
          'enableStatusBar': card.enableStatusBar,
          'accentHex': colorToHex(card.accentColor),
          'themeColors': card.themeColors.map(colorToHex).toList(),
          'portraitUrl': card.portraitAssetOrUrl ?? '',
          'portraitType': card.effectivePortraitType.apiValue,
          'portraitMeta': card.portraitMeta.toJson(),
          'voiceConfig': card.effectiveVoiceConfig.toJson(),
        },
      );
      final updated = _readSavedCard(res, id: card.id);
      state = state.map((c) => c.id == updated.id ? updated : c).toList();
      return updated;
    }

    state = state.map((c) => c.id == card.id ? card : c).toList();
    return card;
  }

  /// 即时更新本地角色卡的声线配置（供聊天室声线设置保存后瞬间生效）
  void updateCharacterVoiceLocal(
    String characterId,
    CharacterVoiceConfig voiceConfig,
  ) {
    state = state
        .map(
          (c) => c.id == characterId ? c.copyWith(voiceConfig: voiceConfig) : c,
        )
        .toList();
  }

  /// 快速更新指定角色的立绘（静态 / 动态 WebP / GIF / MP4 / Live2D）并同步云端
  Future<CharacterCardModel?> updateCharacterPortrait(
    String characterId, {
    required String portraitUrl,
    required PortraitMediaType portraitType,
    required PortraitMediaMeta portraitMeta,
  }) async {
    final existing = getById(characterId);
    if (existing == null) return null;

    if (TavernApiClient.instance.hasToken && existing.isCustom) {
      final res = await TavernApiClient.instance.updateCharacterPortrait(
        characterId,
        portraitUrl: portraitUrl,
        portraitType: portraitType.apiValue,
        portraitMeta: portraitMeta.toJson(),
      );
      final updated = _readSavedCard(res, id: characterId);
      state = state.map((c) => c.id == updated.id ? updated : c).toList();
      return updated;
    }

    final resolvedUrl = resolveTavernMediaUrl(portraitUrl);
    final updated = existing.copyWith(
      portraitAssetOrUrl: resolvedUrl,
      portraitType: portraitType,
      portraitMeta: portraitMeta,
    );
    state = state.map((c) => c.id == updated.id ? updated : c).toList();
    return updated;
  }

  Future<void> deleteCustomTavern(String id) async {
    if (TavernApiClient.instance.hasToken) {
      final res = await TavernApiClient.instance.deleteJson('/api/characters/$id');
      if (res['ok'] == false) throw const ApiException('服务器未确认删除角色');
    }
    _revision++;
    state = state.where((c) => c.id != id).toList();
  }

  CharacterCardModel? getById(String id) {
    for (final c in state) {
      if (c.id == id) return c;
    }
    return null;
  }

  static ({
    String name,
    String title,
    String persona,
    String firstMes,
    List<String> alternateGreetings,
    List<String> tags,
    List<WorldbookEntryModel> embeddedLorebook,
    String embeddedLorebookTitle,
    String embeddedLorebookSummary,
    String rawJson,
  })? tryParseCharacterCardJson(String rawJson) {
    try {
      final cleanedRaw = rawJson.trim();
      final decoded = jsonDecode(cleanedRaw);
      if (decoded is! Map<String, dynamic>) return null;

      final data = decoded['data'] is Map<String, dynamic>
          ? decoded['data'] as Map<String, dynamic>
          : decoded;

      final name = (data['name'] ?? '').toString().trim();
      if (name.isEmpty) return null;

      final creatorNotes = (data['creator_notes'] ?? '').toString().trim();
      final scenario = (data['scenario'] ?? '').toString().trim();
      final description = (data['description'] ?? '').toString().trim();
      final personality = (data['personality'] ?? '').toString().trim();
      final systemPrompt = (data['system_prompt'] ?? '').toString().trim();
      final firstMes = (data['first_mes'] ?? data['firstMessage'] ?? '').toString().trim();

      final rawAlts = data['alternate_greetings'];
      final altGreetings = rawAlts is List
          ? rawAlts
              .map((e) => e?.toString().trim() ?? '')
              .where((e) => e.isNotEmpty)
              .take(20)
              .toList()
          : <String>[];

      final rawTags = data['tags'];
      final parsedTags = rawTags is List
          ? rawTags
              .map((e) => e.toString().trim())
              .where((e) => e.isNotEmpty)
              .take(5)
              .toList()
          : <String>[];

      final combinedPersona = [
        if (systemPrompt.isNotEmpty) systemPrompt,
        if (description.isNotEmpty) description,
        if (personality.isNotEmpty) '性格特征：$personality',
        if (scenario.isNotEmpty) '酒馆场景：$scenario',
      ].join('\n\n');

      final parsedBook =
          WorldbookLibraryNotifier.parseSillyTavernWorldbook(cleanedRaw);
      final embEntries = parsedBook?.entries ?? const <WorldbookEntryModel>[];
      final embTitle = (parsedBook?.title ?? '').trim().isNotEmpty
          ? parsedBook!.title.trim()
          : (embEntries.isNotEmpty ? '$name · 配套世界书' : '');
      final embSummary = (parsedBook?.summary ?? '').trim();

      return (
        name: name,
        title: creatorNotes.isNotEmpty ? creatorNotes : '自定义导入酒馆角色',
        persona: combinedPersona,
        firstMes: firstMes,
        alternateGreetings: altGreetings,
        tags: parsedTags,
        embeddedLorebook: embEntries,
        embeddedLorebookTitle: embTitle,
        embeddedLorebookSummary: embSummary,
        rawJson: cleanedRaw,
      );
    } catch (_) {
      return null;
    }
  }
}

final characterListProvider =
    NotifierProvider<CharacterListNotifier, List<CharacterCardModel>>(
  CharacterListNotifier.new,
);
