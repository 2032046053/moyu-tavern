import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../characters/domain/portrait_media.dart';
import '../domain/worldbook_package.dart';

const List<WorldbookPackageModel> _initialWorldbooks = [
  WorldbookPackageModel(
    id: 'wb_sakura_live',
    title: '音律联觉 · 地下乐队偶像企划书',
    author: '墨屿馆长',
    summary:
        '收录地下Livehouse演出生态、乐队排练日常、幕后庆功宴事件与专属好感演出彩蛋，下载即可解锁配套新角色「星野 奏」！',
    coverAsset: TavernPortraitImage.sakuraBannerAnimated,
    accentColor: Color(0xFFFB7299),
    tags: ['附赠新角色', '都市偶像', '轻喜剧', '音律'],
    downloadsCount: 1286,
    entries: [
      WorldbookEntryModel(
        id: 'e_livehouse',
        title: 'Livehouse「回声地下室」设定',
        keywords: '演出, 舞台, Livehouse, 排练',
        content: '位于旧商业街地下的独立音乐酒馆，每逢周五晚举办不插电即兴夜场，后台冰箱永远塞满草莓牛奶与气泡水。',
        isConstant: true,
      ),
      WorldbookEntryModel(
        id: 'e_encore',
        title: '安可曲隐藏剧情触发',
        keywords: '安可, 新歌, 吉他, 独奏',
        content: '当好感度高于 70 且提及写新歌时，{{char}} 会悄悄邀请 {{user}} 在打烊后留在空无一人的台下试听未公开 Demo。',
      ),
    ],
    bundledCharacter: CharacterCardModel(
      id: 'char_hoshino_kanade',
      name: '星野 奏',
      title: '回声地下室 · 草莓汽水主唱',
      tagline: '「喂，今晚前排可给你留了专座，敢提前退场就罚你请全队喝冰阔落！」',
      tags: ['音律', '元气', '日常', '世界书配套'],
      openingMessage:
          '*后台休息室的门被推开一条缝，带着舞台余热的少女把耳机往脖子上随手一挂，将一罐冰凉的草莓汽水贴在你的脸颊上。*\n\n'
          '「发什么呆呀，{{user}}！下半场马上要调音了——刚才第一首歌的副歌，你有没有认真听我看你的那一眼？」',
      systemPersona: '独立乐队主唱兼驻唱酒馆看板娘，元气直球、略带小傲娇，对音乐极度认真。',
      initialLocation: 'Livehouse 后台休息室',
      initialAffinity: 68,
      themeColors: [Color(0xFF3A182E), Color(0xFF5C2344), Color(0xFF1F1020)],
      accentColor: Color(0xFFFB7299),
      lorebookCount: 3,
      lastMessagePreview: '刚才第一首歌的副歌，你有没有认真听？',
      lastActiveLabel: '世界书解锁',
      portraitAssetOrUrl: TavernPortraitImage.sakuraBannerAnimated,
      portraitType: PortraitMediaType.animatedImage,
      portraitMeta: PortraitMediaMeta(
        mediaUrl: TavernPortraitImage.sakuraBannerAnimated,
        posterUrl: TavernPortraitImage.sakuraBanner,
        format: 'webp',
        loop: true,
      ),
    ),
  ),
  WorldbookPackageModel(
    id: 'wb_azure_academy',
    title: '夏空学园 · 联邦理事会奇谭录',
    author: '墨屿馆长',
    summary:
        '完整构建海滨学园都市六大社团分布、甜品部秘密据点、课后值日委托系统，下载可同步获取配套角色「天海 汐」！',
    coverAsset: TavernPortraitImage.azureBanner,
    accentColor: Color(0xFF2EA8FF),
    tags: ['附赠新角色', '学园日常', '清新奇幻'],
    downloadsCount: 942,
    entries: [
      WorldbookEntryModel(
        id: 'e_academy',
        title: '汐风海滨学园都市总览',
        keywords: '学园, 理事会, 海滨, 轻轨',
        content: '建于人工海岛上的自治学园城，纯白风车与蔚蓝跨海轻轨贯穿全城，放学后的海堤便利店是最热闹的情报交换处。',
        isConstant: true,
      ),
    ],
    bundledCharacter: CharacterCardModel(
      id: 'char_amami_shio',
      name: '天海 汐',
      title: '汐风学园 · 屋顶风纪委员',
      tagline: '「海风正好呢，{{user}}老师。下午的巡查报告……可以允许我先偷懒五分钟吗？」',
      tags: ['学园', '治愈', '清新', '世界书配套'],
      openingMessage:
          '*海风吹起天台护栏边的白衬衫衣角，少女正扶着栏杆远眺跨海轻轨，听见脚步声后转过身，眼底漾开清澈的笑意。*\n\n'
          '「找到我啦，{{user}}。给你留了一半海盐冰棍——快趁还没化掉接过去吧。」',
      systemPersona: '认真负责却偶尔喜欢在天台吹海风放空的少女委员，温柔体贴，信赖玩家。',
      initialLocation: '学园本馆 · 临海天台',
      initialAffinity: 72,
      themeColors: [Color(0xFF102840), Color(0xFF1B456B), Color(0xFF0B1A2A)],
      accentColor: Color(0xFF2EA8FF),
      lorebookCount: 2,
      lastMessagePreview: '给你留了一半海盐冰棍——快接过去吧。',
      lastActiveLabel: '世界书解锁',
      portraitAssetOrUrl: TavernPortraitImage.azureBanner,
    ),
  ),
  WorldbookPackageModel(
    id: 'wb_star_codex',
    title: '星渊秘典 · 十二星环与失落纪元',
    author: '墨屿馆长',
    summary:
        '塞拉菲娜深度扩展世界书：补全黄道禁术、星尘魔药配方、古神低语代价与塔底封印回廊，让奇幻长文推演细节翻倍。',
    coverAsset: TavernPortraitImage.seraphinaPortrait,
    accentColor: Color(0xFF9D8CFF),
    tags: ['奇幻扩展', '长文设定集', '魔法体系'],
    downloadsCount: 1650,
    entries: [
      WorldbookEntryModel(
        id: 'e_astrolabe',
        title: '黄铜星轨仪三大铁律',
        keywords: '星轨, 预言, 占星, 观测',
        content: '凡窥探未来超过三日者，必承受“失眠症”反噬；唯有与命定旅人共饮星尘红茶方可平息精神躁动。',
        isConstant: true,
      ),
    ],
  ),
  WorldbookPackageModel(
    id: 'wb_crimson_tales',
    title: '浮世百物语 · 旧书巷夜行志异',
    author: '墨屿馆长',
    summary:
        '微悬疑国风志怪扩展包：雨夜纸伞借物规矩、古籍修复秘闻、茶馆子时鬼市交易暗语，适配古风与怪谈类酒馆角色。',
    coverAsset: TavernPortraitImage.crimsonPortrait,
    accentColor: Color(0xFFD94E4E),
    tags: ['国风志怪', '悬疑规则', '通用世界书'],
    downloadsCount: 830,
    entries: [
      WorldbookEntryModel(
        id: 'e_night_market',
        title: '子时旧书巷鬼市规矩',
        keywords: '鬼市, 灯笼, 纸伞, 子时',
        content: '子时三刻起雾后，檐下挂红灯笼者只换故事不收银钱；撑绯红油纸伞穿巷，百鬼自避三尺。',
        isConstant: true,
      ),
    ],
  ),
];

@immutable
class WorldbookLibraryState {
  const WorldbookLibraryState({
    required this.catalog,
    required this.downloadedByUser,
    this.personalBooksByUser = const {},
  });

  final List<WorldbookPackageModel> catalog;
  final Map<String, Set<String>> downloadedByUser;
  final Map<String, List<WorldbookPackageModel>> personalBooksByUser;

  bool isDownloaded(String userId, String bookId) {
    return downloadedByUser[userId]?.contains(bookId) ?? false;
  }

  /// 返回用户账号拥有的全部世界书（含：个人本地导入的私有世界书 + 公共世界书库免费领取的世界书）
  List<WorldbookPackageModel> booksForUser(String userId) {
    final result = <WorldbookPackageModel>[];
    final seen = <String>{};

    final personal = personalBooksByUser[userId] ?? const <WorldbookPackageModel>[];
    for (final b in personal) {
      if (seen.add(b.id)) {
        result.add(b);
      }
    }

    final owned = downloadedByUser[userId] ?? const <String>{};
    for (final b in catalog) {
      if (owned.contains(b.id) && seen.add(b.id)) {
        result.add(b);
      }
    }
    return result;
  }

  WorldbookLibraryState copyWith({
    List<WorldbookPackageModel>? catalog,
    Map<String, Set<String>>? downloadedByUser,
    Map<String, List<WorldbookPackageModel>>? personalBooksByUser,
  }) {
    return WorldbookLibraryState(
      catalog: catalog ?? this.catalog,
      downloadedByUser: downloadedByUser ?? this.downloadedByUser,
      personalBooksByUser: personalBooksByUser ?? this.personalBooksByUser,
    );
  }
}

/// 世界书库状态管理器（已对接 https://tavern.moyubooks.icu 云端共享书库）
class WorldbookLibraryNotifier extends Notifier<WorldbookLibraryState> {
  @override
  WorldbookLibraryState build() {
    return const WorldbookLibraryState(
      catalog: _initialWorldbooks,
      downloadedByUser: {},
    );
  }

  static WorldbookPackageModel _fromServerJson(Map<String, dynamic> j) {
    final rawEntries = j['entries'];
    final entries = rawEntries is List
        ? rawEntries.whereType<Map<String, dynamic>>().map((e) {
          final rawDelay = e['delayUntilRecursion'];
          final delayBool = rawDelay == true ||
              (rawDelay is num && rawDelay.toInt() > 0);
          return WorldbookEntryModel(
            id: (e['id'] ?? '').toString(),
            title: (e['title'] ?? '设定').toString(),
            keywords: (e['keywords'] ?? '常驻设定').toString(),
            content: (e['content'] ?? '').toString(),
            isConstant: e['isConstant'] == true || e['constant'] == true,
            secondaryKeywords: (e['secondaryKeywords'] ?? '').toString(),
            selectiveLogic: (e['selectiveLogic'] as num?)?.toInt() ?? 0,
            order: (e['order'] as num?)?.toInt() ?? 100,
            enabled: e['enabled'] != false && e['disable'] != true,
            ignoreBudget: e['ignoreBudget'] == true,
            excludeRecursion: e['excludeRecursion'] == true,
            preventRecursion: e['preventRecursion'] == true,
            delayUntilRecursion: delayBool,
            selective: e['selective'] != false,
            caseSensitive: e['caseSensitive'] is bool
                ? e['caseSensitive'] as bool
                : null,
            matchWholeWords: e['matchWholeWords'] is bool
                ? e['matchWholeWords'] as bool
                : null,
            entryScanDepth: (e['entryScanDepth'] as num?)?.toInt(),
            skillSummary: (e['skillSummary'] ?? '').toString(),
            triggerWhen: (e['triggerWhen'] ?? '').toString(),
            skillSource: (e['skillSource'] ?? '').toString(),
          );
          }).toList()
        : <WorldbookEntryModel>[];

    final rawTags = j['tags'];
    final tags = rawTags is List
        ? rawTags.map((t) => t.toString()).toList()
        : <String>['世界书'];

    CharacterCardModel? bundled;
    if (j['bundledCharacter'] is Map<String, dynamic>) {
      final bc = j['bundledCharacter'] as Map<String, dynamic>;
      final rawBundledPortrait = (bc['portrait_url'] ?? '').toString().trim();
      var resolvedBundledPortrait = rawBundledPortrait.isEmpty
          ? TavernPortraitImage.sakuraBannerAnimated
          : TavernPortraitImage.normalizeBuiltInAsset(rawBundledPortrait);
      if (resolvedBundledPortrait.startsWith('/uploads/')) {
        resolvedBundledPortrait =
            '${TavernApiClient.instance.baseUrl}$resolvedBundledPortrait';
      }
      final bundledPoster =
          TavernPortraitImage.staticPosterForBuiltInAsset(resolvedBundledPortrait);
      final bundledType =
          PortraitMediaTypeExt.inferFromUrl(resolvedBundledPortrait);
      bundled = CharacterCardModel(
        id: (bc['id'] ?? 'wb_char_${j['id']}').toString(),
        name: (bc['name'] ?? '配套角色').toString(),
        title: (bc['title'] ?? '世界书配套角色').toString(),
        tagline: (bc['tagline'] ?? '').toString(),
        tags: const ['世界书配套'],
        openingMessage: (bc['opening_message'] ?? '').toString(),
        themeColors: const [
          Color(0xFF1F163D),
          Color(0xFF392363),
          Color(0xFF12182D),
        ],
        accentColor: parseHexColor((bc['accent_hex'] ?? '#FB7299').toString()),
        lorebookCount:
            (j['entriesCount'] as num?)?.toInt() ?? entries.length,
        lastMessagePreview: (bc['tagline'] ?? '').toString(),
        lastActiveLabel: '世界书解锁',
        portraitAssetOrUrl: resolvedBundledPortrait,
        portraitType: bundledType,
        portraitMeta: bundledType == PortraitMediaType.animatedImage
            ? PortraitMediaMeta(
                mediaUrl: resolvedBundledPortrait,
                posterUrl: bundledPoster ?? '',
                format: PortraitMediaTypeExt.inferFormatFromUrl(
                  resolvedBundledPortrait,
                ),
                loop: true,
              )
            : PortraitMediaMeta.empty,
      );
    }

    final cover = (j['coverUrl'] ?? '').toString().trim();
    var resolvedCover = cover.isEmpty
        ? TavernPortraitImage.sakuraBannerAnimated
        : TavernPortraitImage.normalizeBuiltInAsset(cover);
    if (resolvedCover.startsWith('/uploads/')) {
      resolvedCover = '${TavernApiClient.instance.baseUrl}$resolvedCover';
    }
    final entriesCount =
        (j['entriesCount'] as num?)?.toInt() ?? entries.length;
    final constantCount = (j['constantCount'] as num?)?.toInt();
    final selectiveCount = (j['selectiveCount'] as num?)?.toInt();
    final entriesLoaded = j['entriesLoaded'] is bool
        ? j['entriesLoaded'] == true
        : (entries.isNotEmpty || entriesCount == 0);

    return WorldbookPackageModel(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '未命名世界书').toString(),
      author: (j['author'] ?? '墨屿馆长').toString(),
      summary: (j['summary'] ?? '').toString(),
      coverAsset: resolvedCover,
      accentColor: parseHexColor((j['accentHex'] ?? '#FB7299').toString()),
      tags: tags,
      entries: entries,
      downloadsCount: (j['downloadsCount'] as num?)?.toInt() ?? 0,
      entriesCountOverride: entriesCount,
      constantCountOverride: constantCount,
      selectiveCountOverride: selectiveCount,
      entriesLoaded: entriesLoaded,
      bundledCharacter: bundled,
      isOfficial: j['isOfficial'] == true,
      isPrivate: j['isPrivate'] == true,
      canEdit: j['canEdit'] == true || j['isPrivate'] == true,
      targetGender: (j['targetGender'] ?? 'male').toString().trim().toLowerCase(),
    );
  }

  Future<void> syncFromServer() async {
    if (!TavernApiClient.instance.hasToken) return;
    final userId = ref.read(authControllerProvider).user?.id;
    if (userId == null) return;

    try {
      // 并行按 lite 摘要模式拉取书库与个人书架，大幅缩减带宽与主线程 JSON 解析耗时
      final results = await Future.wait<Map<String, dynamic>?>([
        TavernApiClient.instance
            .getJson('/api/worldbooks?lite=true')
            .then<Map<String, dynamic>?>((v) => v)
            .catchError((_) => null),
        TavernApiClient.instance
            .getJson('/api/worldbooks/mine?lite=true')
            .then<Map<String, dynamic>?>((v) => v)
            .catchError((_) => null),
      ]);
      final res = results[0];
      final mineRes = results[1];
      if (res == null && mineRes == null) return;

      // 保留内存中已按需加载过的词条详情，避免刷新列表后丢失已展开缓存
      final prevLoadedEntries = <String, List<WorldbookEntryModel>>{};
      for (final b in state.catalog) {
        if (b.entriesLoaded && b.entries.isNotEmpty) {
          prevLoadedEntries[b.id] = b.entries;
        }
      }
      for (final b in state.personalBooksByUser[userId] ?? const <WorldbookPackageModel>[]) {
        if (b.entriesLoaded && b.entries.isNotEmpty) {
          prevLoadedEntries[b.id] = b.entries;
        }
      }

      WorldbookPackageModel mergeCachedEntries(WorldbookPackageModel model) {
        if (!model.entriesLoaded && prevLoadedEntries.containsKey(model.id)) {
          return model.copyWith(
            entries: prevLoadedEntries[model.id],
            entriesLoaded: true,
          );
        }
        return model;
      }

      final list = res?['worldbooks'];
      final ownedSet = <String>{
        ...(state.downloadedByUser[userId] ?? const <String>{}),
      };
      final books = list is List ? <WorldbookPackageModel>[] : state.catalog;
      if (list is List) {
        ownedSet.clear();
        for (final item in list.whereType<Map<String, dynamic>>()) {
          final model = mergeCachedEntries(_fromServerJson(item));
          books.add(model);
          if (item['isDownloaded'] == true) {
            ownedSet.add(model.id);
          }
        }
      }

      final mineList = mineRes?['worldbooks'];
      final personalBooks = mineList is List
          ? <WorldbookPackageModel>[]
          : (state.personalBooksByUser[userId] ?? const <WorldbookPackageModel>[]);
      if (mineList is List) {
        for (final item in mineList.whereType<Map<String, dynamic>>()) {
          final model = mergeCachedEntries(_fromServerJson(item));
          personalBooks.add(model);
          ownedSet.add(model.id);
        }
      }

      state = state.copyWith(
        catalog: books,
        downloadedByUser: {
          ...state.downloadedByUser,
          userId: ownedSet,
        },
        personalBooksByUser: {
          ...state.personalBooksByUser,
          userId: personalBooks,
        },
      );
    } catch (_) {}
  }

  /// 将后端随角色卡同步导入返回的配套世界书即时合并到个人世界书架状态
  void upsertServerWorldbook(Map<String, dynamic> rawWorldbook) {
    final userId = ref.read(authControllerProvider).user?.id ?? 'u_guest';
    final model = _fromServerJson(rawWorldbook);
    if (model.id.trim().isEmpty) return;
    final currentPersonal =
        state.personalBooksByUser[userId] ?? const <WorldbookPackageModel>[];
    final nextPersonal = [
      model,
      ...currentPersonal.where((b) => b.id != model.id),
    ];
    final nextOwned = {
      ...(state.downloadedByUser[userId] ?? const <String>{}),
      model.id,
    };
    state = state.copyWith(
      downloadedByUser: {
        ...state.downloadedByUser,
        userId: nextOwned,
      },
      personalBooksByUser: {
        ...state.personalBooksByUser,
        userId: nextPersonal,
      },
    );
  }

  /// 按需加载单本世界书的完整词条详情并缓存到状态中
  Future<WorldbookPackageModel?> loadBookDetail(String bookId) async {
    if (!TavernApiClient.instance.hasToken) return null;
    try {
      final res = await TavernApiClient.instance.getJson(
        '/api/worldbooks/${Uri.encodeComponent(bookId)}',
      );
      final raw = res['worldbook'];
      if (raw is! Map<String, dynamic>) return null;
      final full = _fromServerJson(raw).copyWith(entriesLoaded: true);

      final nextCatalog = state.catalog
          .map((b) => b.id == bookId ? full : b)
          .toList();
      final nextPersonal = <String, List<WorldbookPackageModel>>{};
      state.personalBooksByUser.forEach((uid, list) {
        nextPersonal[uid] =
            list.map((b) => b.id == bookId ? full : b).toList();
      });

      state = state.copyWith(
        catalog: nextCatalog,
        personalBooksByUser: nextPersonal,
      );
      return full;
    } catch (_) {
      return null;
    }
  }

  /// 独立导入个人世界书（支持 SillyTavern JSON 解析后的词条，可选直接绑定到指定角色）
  Future<WorldbookPackageModel> importPersonalWorldbook({
    required String userId,
    required String title,
    required String summary,
    required List<WorldbookEntryModel> entries,
    WorldbookLoadMode defaultLoadMode = WorldbookLoadMode.hybrid,
    String? bindToCharacterId,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/worldbooks/import',
          {
            'title': title,
            'summary': summary,
            'defaultLoadMode': defaultLoadMode.apiValue,
            if (bindToCharacterId != null && bindToCharacterId.isNotEmpty)
              'bindToCharacterId': bindToCharacterId,
            'shareToLibrary': false,
            'entries': entries.map((e) => e.toApiJson()).toList(),
          },
        );
        if (res['worldbook'] is Map<String, dynamic>) {
          final created =
              _fromServerJson(res['worldbook'] as Map<String, dynamic>);
          await syncFromServer();
          return created;
        }
      } catch (_) {}
    }

    // 离线/游客回退：本地保存至个人世界书列表
    final localBook = WorldbookPackageModel(
      id: 'wb_imp_${DateTime.now().millisecondsSinceEpoch}',
      title: title,
      author: ref.read(authControllerProvider).user?.nickname ?? '旅人',
      summary: summary,
      coverAsset: TavernPortraitImage.sakuraBannerAnimated,
      accentColor: const Color(0xFF8B5CF6),
      tags: const ['个人导入', 'SillyTavern 兼容'],
      entries: List.unmodifiable(entries),
      downloadsCount: 1,
      isOfficial: false,
      isPrivate: true,
    );
    final currentPersonal = [
      localBook,
      ...(state.personalBooksByUser[userId] ?? const <WorldbookPackageModel>[]),
    ];
    final currentOwned = {
      ...(state.downloadedByUser[userId] ?? const <String>{}),
      localBook.id,
    };
    state = state.copyWith(
      downloadedByUser: {
        ...state.downloadedByUser,
        userId: currentOwned,
      },
      personalBooksByUser: {
        ...state.personalBooksByUser,
        userId: currentPersonal,
      },
    );
    return localBook;
  }

  Future<bool> removePersonalWorldbook({
    required String userId,
    required String bookId,
  }) async {
    var deletedPermanently = false;
    int? serverDownloadsCount;
    if (TavernApiClient.instance.hasToken) {
      final res = await TavernApiClient.instance.deleteJson(
        '/api/worldbooks/mine/${Uri.encodeComponent(bookId)}',
      );
      deletedPermanently = res['deletedPermanently'] == true;
      final rawCount = res['downloadsCount'];
      if (rawCount is num) {
        serverDownloadsCount = rawCount.toInt();
      }
    } else {
      final personal =
          state.personalBooksByUser[userId] ?? const <WorldbookPackageModel>[];
      deletedPermanently =
          personal.any((b) => b.id == bookId && b.isPrivate);
    }

    final nextPersonal =
        (state.personalBooksByUser[userId] ?? const <WorldbookPackageModel>[])
            .where((b) => b.id != bookId)
            .toList();
    final nextOwned = {
      ...(state.downloadedByUser[userId] ?? const <String>{}),
    }..remove(bookId);

    final nextCatalog = <WorldbookPackageModel>[];
    for (final b in state.catalog) {
      if (b.id == bookId) {
        if (deletedPermanently || b.isPrivate) {
          continue;
        }
        nextCatalog.add(
          b.copyWith(
            downloadsCount: serverDownloadsCount ??
                (b.downloadsCount > 0 ? b.downloadsCount - 1 : 0),
          ),
        );
      } else {
        nextCatalog.add(b);
      }
    }

    state = state.copyWith(
      catalog: nextCatalog,
      downloadedByUser: {
        ...state.downloadedByUser,
        userId: nextOwned,
      },
      personalBooksByUser: {
        ...state.personalBooksByUser,
        userId: nextPersonal,
      },
    );
    return deletedPermanently;
  }

  Future<({bool addedCharacter, String? characterName})> downloadToAccount({
    required String userId,
    required String bookId,
  }) async {
    final currentOwned = {
      ...(state.downloadedByUser[userId] ?? const <String>{}),
    };
    if (currentOwned.contains(bookId)) {
      return (addedCharacter: false, characterName: null);
    }

    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/worldbooks/$bookId/download',
          const {},
        );
        currentOwned.add(bookId);
        final dlCount = (res['downloadsCount'] as num?)?.toInt();
        state = state.copyWith(
          catalog: state.catalog.map((b) {
            if (b.id == bookId) {
              return b.copyWith(
                downloadsCount: dlCount ?? (b.downloadsCount + 1),
              );
            }
            return b;
          }).toList(),
          downloadedByUser: {
            ...state.downloadedByUser,
            userId: currentOwned,
          },
        );

        final unlocked = res['unlockedCharacter'];
        if (unlocked is Map<String, dynamic>) {
          await ref.read(characterListProvider.notifier).syncFromServer();
          return (
            addedCharacter: true,
            characterName: (unlocked['name'] ?? '').toString(),
          );
        }
        return (addedCharacter: false, characterName: null);
      } catch (_) {}
    }

    // 游客或离线回退
    currentOwned.add(bookId);
    WorldbookPackageModel? targetBook;
    final updatedCatalog = state.catalog.map((book) {
      if (book.id == bookId) {
        targetBook = book;
        return book.copyWith(downloadsCount: book.downloadsCount + 1);
      }
      return book;
    }).toList();

    state = state.copyWith(
      catalog: updatedCatalog,
      downloadedByUser: {
        ...state.downloadedByUser,
        userId: currentOwned,
      },
    );

    final companion = targetBook?.bundledCharacter;
    if (companion != null) {
      final shelfNotifier = ref.read(characterListProvider.notifier);
      if (shelfNotifier.getById(companion.id) == null) {
        await shelfNotifier.addCustomTavern(companion);
        return (addedCharacter: true, characterName: companion.name);
      }
    }
    return (addedCharacter: false, characterName: null);
  }

  /// 构造世界书发布请求体（P0-5：完整保留 SillyTavern 二级关键词、触发逻辑、排序与启用状态）
  static Map<String, dynamic> buildPublishPayload(
    WorldbookPackageModel newBook,
  ) {
    final bc = newBook.bundledCharacter;
    return <String, dynamic>{
      'title': newBook.title,
      'summary': newBook.summary,
      'coverUrl': newBook.coverAsset,
      'accentHex': colorToHex(newBook.accentColor),
      'tags': newBook.tags,
      'entries': newBook.entries.map((e) => e.toApiJson()).toList(),
      if (bc != null)
        'bundledCharacter': {
          'name': bc.name,
          'title': bc.title,
          'openingMessage': bc.openingMessage,
          'systemPersona': bc.systemPersona,
          'accentHex': colorToHex(bc.accentColor),
          'portraitUrl': bc.portraitAssetOrUrl ?? newBook.coverAsset,
        },
    };
  }

  Future<void> publishNewWorldbook({
    required WorldbookPackageModel newBook,
    required String creatorUserId,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      final res = await TavernApiClient.instance.postJson(
        '/api/worldbooks',
        buildPublishPayload(newBook),
      );
      if (res['worldbook'] is Map<String, dynamic>) {
        await syncFromServer();
        await ref.read(characterListProvider.notifier).syncFromServer();
        return;
      }
      throw StateError('世界书发布未返回有效结果，请稍后重试。');
    }

    final currentOwned = {
      ...(state.downloadedByUser[creatorUserId] ?? const <String>{}),
      newBook.id,
    };
    state = state.copyWith(
      catalog: [newBook, ...state.catalog],
      downloadedByUser: {
        ...state.downloadedByUser,
        creatorUserId: currentOwned,
      },
    );
    if (newBook.bundledCharacter != null) {
      final shelfNotifier = ref.read(characterListProvider.notifier);
      if (shelfNotifier.getById(newBook.bundledCharacter!.id) == null) {
        await shelfNotifier.addCustomTavern(newBook.bundledCharacter!);
      }
    }
  }

  static ({String title, String summary, List<WorldbookEntryModel> entries})?
      parseSillyTavernWorldbook(String rawJson) {
    try {
      final decoded = jsonDecode(rawJson);
      String title = '';
      String summary = '';
      dynamic entriesRaw;

      if (decoded is Map<String, dynamic>) {
        dynamic extractBookNode(Map<String, dynamic> root) {
          final data = root['data'] is Map
              ? Map<String, dynamic>.from(root['data'] as Map)
              : null;
          const keys = ['character_book', 'lorebook', 'worldbook', 'world_info'];
          for (final parent in [
            if (data != null) data,
            root,
            if (data != null && data['extensions'] is Map)
              Map<String, dynamic>.from(data['extensions'] as Map),
            if (root['extensions'] is Map)
              Map<String, dynamic>.from(root['extensions'] as Map),
          ]) {
            for (final k in keys) {
              var cand = parent[k];
              if (cand is String && cand.trim().isNotEmpty) {
                try {
                  cand = jsonDecode(cand);
                } catch (_) {}
              }
              if (cand is Map && cand['entries'] != null) {
                return Map<String, dynamic>.from(cand);
              }
              if (cand is List && cand.isNotEmpty) {
                return cand;
              }
            }
          }
          return null;
        }

        final embeddedBook = extractBookNode(decoded);
        if (embeddedBook is Map<String, dynamic>) {
          title = (embeddedBook['name'] ??
                  embeddedBook['title'] ??
                  (decoded['data'] is Map ? (decoded['data'] as Map)['name'] : null) ??
                  decoded['name'] ??
                  '')
              .toString()
              .trim();
          summary = (embeddedBook['description'] ?? embeddedBook['summary'] ?? '')
              .toString()
              .trim();
          entriesRaw = embeddedBook['entries'];
        } else if (embeddedBook is List) {
          title = ((decoded['data'] is Map ? (decoded['data'] as Map)['name'] : null) ??
                  decoded['name'] ??
                  '')
              .toString()
              .trim();
          entriesRaw = embeddedBook;
        } else {
          title = (decoded['name'] ?? decoded['title'] ?? '').toString().trim();
          summary = (decoded['description'] ?? decoded['summary'] ?? '')
              .toString()
              .trim();
          entriesRaw = decoded['entries'];
        }
      } else if (decoded is List) {
        entriesRaw = decoded;
      }

      final List<dynamic> list;
      if (entriesRaw is Map) {
        list = entriesRaw.values.toList();
      } else if (entriesRaw is List) {
        list = entriesRaw;
      } else {
        return null;
      }

      final result = <WorldbookEntryModel>[];
      var i = 0;
      for (final item in list) {
        if (item is! Map) continue;
        final content = (item['content'] ?? item['entry'] ?? '')
            .toString()
            .trim();
        if (content.isEmpty) continue;

        dynamic pickFirstNonEmpty(Map<dynamic, dynamic> map, List<String> fields) {
          for (final field in fields) {
            final v = map[field];
            if (v == null) continue;
            if (v is List && v.every((e) => e.toString().trim().isEmpty)) {
              continue;
            }
            if (v is String && v.trim().isEmpty) continue;
            return v;
          }
          return null;
        }

        final keysRaw = pickFirstNonEmpty(item, const ['key', 'keys', 'keywords']);
        final keys = keysRaw is List
            ? keysRaw
                .map((k) => k.toString().trim())
                .where((k) => k.isNotEmpty)
                .join(', ')
            : (keysRaw ?? '').toString().trim();

        final secRaw = pickFirstNonEmpty(
          item,
          const ['secondary_keys', 'keysecondary', 'secondaryKeywords'],
        );
        final secKeys = secRaw is List
            ? secRaw
                .map((k) => k.toString().trim())
                .where((k) => k.isNotEmpty)
                .join(', ')
            : (secRaw ?? '').toString().trim();

        final ext = item['extensions'] is Map
            ? Map<String, dynamic>.from(item['extensions'] as Map)
            : const <String, dynamic>{};
        final constant = item['constant'] == true ||
            item['isConstant'] == true ||
            keys.isEmpty;
        final enabled = item['disable'] != true &&
            item['enabled'] != false &&
            ext['disable'] != true;
        final order = (item['insertion_order'] as num?)?.toInt() ??
            (item['order'] as num?)?.toInt() ??
            100;
        final logic = (item['selectiveLogic'] as num?)?.toInt() ??
            (ext['selectiveLogic'] as num?)?.toInt() ??
            0;

        final comment = (item['comment'] ??
                item['title'] ??
                item['name'] ??
                (keys.isNotEmpty ? keys.split(',').first : '词条 ${i + 1}'))
            .toString()
            .trim();

        result.add(
          WorldbookEntryModel(
            id: (item['uid'] ?? item['id'] ?? 'imp_${DateTime.now().microsecondsSinceEpoch}_$i')
                .toString(),
            title: comment.isEmpty ? '词条 ${i + 1}' : comment,
            keywords: keys.isEmpty ? '常驻设定' : keys,
            secondaryKeywords: secKeys,
            selectiveLogic: logic,
            content: content,
            isConstant: constant,
            order: order,
            enabled: enabled,
            ignoreBudget: item['ignoreBudget'] == true ||
                ext['ignoreBudget'] == true,
            excludeRecursion: item['excludeRecursion'] == true ||
                ext['excludeRecursion'] == true,
            preventRecursion: item['preventRecursion'] == true ||
                ext['preventRecursion'] == true,
            delayUntilRecursion: item['delayUntilRecursion'] == true ||
                (item['delayUntilRecursion'] is num &&
                    (item['delayUntilRecursion'] as num).toInt() > 0) ||
                ext['delayUntilRecursion'] == true,
            selective: item['selective'] != false,
            caseSensitive: item['caseSensitive'] is bool
                ? item['caseSensitive'] as bool
                : null,
            matchWholeWords: item['matchWholeWords'] is bool
                ? item['matchWholeWords'] as bool
                : null,
            entryScanDepth: (item['entryScanDepth'] as num?)?.toInt() ??
                (item['scanDepth'] as num?)?.toInt(),
            skillSummary: (item['skillSummary'] ?? '').toString(),
            triggerWhen: (item['triggerWhen'] ?? '').toString(),
            skillSource: (item['skillSource'] ?? '').toString(),
          ),
        );
        i++;
      }
      if (result.isEmpty) return null;
      return (title: title, summary: summary, entries: result);
    } catch (_) {
      return null;
    }
  }

  /// 编辑更新个人/可编辑世界书的书名、简介、标签与全部词条并同步状态
  Future<WorldbookPackageModel> updateWorldbook({
    required String userId,
    required String bookId,
    required String title,
    required String summary,
    required List<WorldbookEntryModel> entries,
    List<String>? tags,
  }) async {
    WorldbookPackageModel? updatedBook;
    if (TavernApiClient.instance.hasToken) {
      final res = await TavernApiClient.instance.putJson(
        '/api/worldbooks/${Uri.encodeComponent(bookId)}',
        {
          'title': title.trim(),
          'summary': summary.trim(),
          if (tags != null) 'tags': tags,
          'entries': entries.map((e) => e.toApiJson()).toList(),
        },
      );
      if (res['worldbook'] is Map<String, dynamic>) {
        updatedBook = _fromServerJson(
          res['worldbook'] as Map<String, dynamic>,
        ).copyWith(entriesLoaded: true);
      }
    }

    WorldbookPackageModel applyPatch(WorldbookPackageModel b) {
      if (updatedBook != null) return updatedBook;
      final constCnt = entries.where((e) => e.enabled && e.isConstant).length;
      final selCnt = entries.where((e) => e.enabled && !e.isConstant).length;
      return b.copyWith(
        title: title.trim(),
        summary: summary.trim(),
        tags: tags ?? b.tags,
        entries: List.unmodifiable(entries),
        entriesLoaded: true,
        entriesCountOverride: entries.length,
        constantCountOverride: constCnt,
        selectiveCountOverride: selCnt,
      );
    }

    WorldbookPackageModel? found;
    final nextCatalog = state.catalog.map((b) {
      if (b.id == bookId) {
        final patched = applyPatch(b);
        found = patched;
        return patched;
      }
      return b;
    }).toList();

    final nextPersonal = <String, List<WorldbookPackageModel>>{};
    state.personalBooksByUser.forEach((uid, list) {
      nextPersonal[uid] = list.map((b) {
        if (b.id == bookId) {
          final patched = applyPatch(b);
          found = patched;
          return patched;
        }
        return b;
      }).toList();
    });

    state = state.copyWith(
      catalog: nextCatalog,
      personalBooksByUser: nextPersonal,
    );
    return found ??
        updatedBook ??
        WorldbookPackageModel(
          id: bookId,
          title: title.trim(),
          author: ref.read(authControllerProvider).user?.nickname ?? '旅人',
          summary: summary.trim(),
          coverAsset: TavernPortraitImage.sakuraBannerAnimated,
          accentColor: const Color(0xFF8B5CF6),
          tags: tags ?? const ['个人编辑'],
          entries: List.unmodifiable(entries),
          downloadsCount: 1,
          isOfficial: false,
          isPrivate: true,
          canEdit: true,
        );
  }

  /// 将公共/官方世界书一键克隆为个人可编辑私有副本，可选自动替换当前会话绑定
  Future<WorldbookPackageModel> forkWorldbookForEdit({
    required String userId,
    required WorldbookPackageModel source,
    String? replaceInChatId,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      final res = await TavernApiClient.instance.postJson(
        '/api/worldbooks/${Uri.encodeComponent(source.id)}/fork',
        {
          if (replaceInChatId != null && replaceInChatId.trim().isNotEmpty)
            'replaceInChatId': replaceInChatId.trim(),
        },
      );
      if (res['worldbook'] is Map<String, dynamic>) {
        final created = _fromServerJson(
          res['worldbook'] as Map<String, dynamic>,
        ).copyWith(entriesLoaded: true, canEdit: true);
        final currentPersonal = [
          created,
          ...(state.personalBooksByUser[userId] ??
                  const <WorldbookPackageModel>[])
              .where((b) => b.id != created.id),
        ];
        final currentOwned = {
          ...(state.downloadedByUser[userId] ?? const <String>{}),
          created.id,
        };
        state = state.copyWith(
          downloadedByUser: {...state.downloadedByUser, userId: currentOwned},
          personalBooksByUser: {
            ...state.personalBooksByUser,
            userId: currentPersonal,
          },
        );
        return created;
      }
    }

    // 离线/本地回退克隆
    final cloned = WorldbookPackageModel(
      id: 'wb_fork_${DateTime.now().millisecondsSinceEpoch}',
      title: '${source.title}（个人编辑版）',
      author: ref.read(authControllerProvider).user?.nickname ?? '旅人',
      summary: source.summary,
      coverAsset: source.coverAsset,
      accentColor: source.accentColor,
      tags: ['个人编辑', ...source.tags.where((t) => t != '个人编辑')],
      entries: List.unmodifiable(source.entries),
      downloadsCount: 1,
      entriesLoaded: true,
      isOfficial: false,
      isPrivate: true,
      canEdit: true,
    );
    final currentPersonal = [
      cloned,
      ...(state.personalBooksByUser[userId] ?? const <WorldbookPackageModel>[]),
    ];
    final currentOwned = {
      ...(state.downloadedByUser[userId] ?? const <String>{}),
      cloned.id,
    };
    state = state.copyWith(
      downloadedByUser: {...state.downloadedByUser, userId: currentOwned},
      personalBooksByUser: {
        ...state.personalBooksByUser,
        userId: currentPersonal,
      },
    );
    return cloned;
  }

  /// 执行世界书全面体检检测（支持在线直连服务端或离线本地精准检测）
  Future<WorldbookDiagnosticReport> diagnoseWorldbook(
    WorldbookPackageModel book, {
    String? chatId,
    String scanText = '',
    String? bookLoadMode,
    int? tokenBudget,
    int? scanDepth,
    bool? recursive,
    int maxRecursionDepth = 3,
    List<WorldbookEntryModel>? entriesOverride,
  }) async {
    final targetEntries = entriesOverride ?? book.entries;
    if (TavernApiClient.instance.hasToken) {
      try {
        final endpoint = book.id.trim().isNotEmpty
            ? '/api/worldbooks/${Uri.encodeComponent(book.id)}/diagnose'
            : '/api/worldbooks/diagnose';
        final res = await TavernApiClient.instance.postJson(
          endpoint,
          {
            if (chatId != null && chatId.trim().isNotEmpty)
              'chatId': chatId.trim(),
            'scanText': scanText,
            if (bookLoadMode != null) 'bookLoadMode': bookLoadMode,
            if (tokenBudget != null) 'tokenBudget': tokenBudget,
            if (scanDepth != null) 'scanDepth': scanDepth,
            if (recursive != null) 'recursive': recursive,
            'maxRecursionDepth': maxRecursionDepth,
            if (entriesOverride != null || book.id.trim().isEmpty)
              'entries': targetEntries.map((e) => e.toApiJson()).toList(),
          },
        );
        return WorldbookDiagnosticReport.fromJson(res);
      } catch (_) {}
    }

    return buildLocalDiagnosticReport(
      bookId: book.id,
      title: book.title,
      entries: targetEntries,
      bookLoadMode: bookLoadMode ?? 'hybrid',
      tokenBudget: tokenBudget ?? 16384,
      scanDepth: scanDepth ?? 8,
      recursive: recursive ?? true,
      scanText: scanText,
    );
  }

  static WorldbookDiagnosticReport buildLocalDiagnosticReport({
    required String bookId,
    required String title,
    required List<WorldbookEntryModel> entries,
    String bookLoadMode = 'hybrid',
    int tokenBudget = 16384,
    int scanDepth = 8,
    bool recursive = true,
    String scanText = '',
  }) {
    final issues = <WorldbookDiagnosticIssue>[];
    final heavy = <WorldbookHeavyEntry>[];
    var enabledCnt = 0;
    var disabledCnt = 0;
    var staticCnt = 0;
    var staticTok = 0;
    var dynCnt = 0;
    var dynTok = 0;
    var maxTok = 0;
    var maxTitle = '';
    var maxId = '';
    final unlimited = tokenBudget <= 0;

    if (entries.isEmpty) {
      issues.add(
        const WorldbookDiagnosticIssue(
          severity: 'error',
          code: 'empty_worldbook',
          title: '世界书暂无任何词条',
          detail: '当前词条列表为空，不会向模型注入任何设定。',
          suggestion: '新增至少一条常驻或关键词触发词条。',
        ),
      );
    }

    for (final e in entries) {
      if (!e.enabled) {
        disabledCnt++;
      } else {
        enabledCnt++;
      }
      final trimmedContent = e.content.trim();
      if (trimmedContent.isEmpty) {
        issues.add(
          WorldbookDiagnosticIssue(
            severity: 'error',
            code: 'empty_content',
            title: '词条「${e.title}」正文为空',
            detail: '空白正文会被引擎自动跳过。',
            suggestion: '补充设定正文或删除该词条。',
            entryId: e.id,
            entryTitle: e.title,
          ),
        );
        continue;
      }
      final tok = e.estimatedTokens;
      if (tok > maxTok) {
        maxTok = tok;
        maxTitle = e.title;
        maxId = e.id;
      }
      final isStatic = bookLoadMode == 'constant' ||
          (bookLoadMode == 'hybrid' && e.isConstant);
      final keys = e.keywords
          .replaceAll('，', ',')
          .split(',')
          .map((k) => k.trim())
          .where((k) =>
              k.isNotEmpty &&
              k != '常驻' &&
              k != '常驻设定' &&
              k != '常驻激活' &&
              k != '常驻触发')
          .toList();

      if (e.enabled) {
        if (isStatic) {
          staticCnt++;
          staticTok += tok;
        } else {
          dynCnt++;
          dynTok += tok;
          if (keys.isEmpty) {
            issues.add(
              WorldbookDiagnosticIssue(
                severity: 'error',
                code: 'missing_keywords',
                title: '动态词条「${e.title}」缺少有效关键词',
                detail: '未配置关键词且未开启常驻，对话中永远不会被触发。',
                suggestion: '补充触发关键词或切换为常驻设定。',
                entryId: e.id,
                entryTitle: e.title,
              ),
            );
          }
        }
        if (!e.ignoreBudget && !unlimited && tok > tokenBudget) {
          issues.add(
            WorldbookDiagnosticIssue(
              severity: 'error',
              code: 'oversized_entry',
              title: '词条「${e.title}」单条超当前预算（~$tok > $tokenBudget tok）',
              detail: '触发时会被预算直接跳过。',
              suggestion: '调大预算至 16384 / 0（不限额），或勾选「无视回复限额」。',
              entryId: e.id,
              entryTitle: e.title,
            ),
          );
        }
        if (!isStatic &&
            e.delayUntilRecursion &&
            (!recursive || e.excludeRecursion)) {
          issues.add(
            WorldbookDiagnosticIssue(
              severity: 'warning',
              code: 'dead_delay_recursion',
              title: '词条「${e.title}」无法被递归唤醒',
              detail: '开启了延迟到递归，但当前无法通过递归触发。',
              suggestion: '开启递归并取消该词条的「不可递归」。',
              entryId: e.id,
              entryTitle: e.title,
            ),
          );
        }
      }

      heavy.add(
        WorldbookHeavyEntry(
          id: e.id,
          title: e.title,
          zone: isStatic ? 'static' : 'dynamic',
          tokens: tok,
          chars: trimmedContent.length,
          enabled: e.enabled,
          ignoreBudget: e.ignoreBudget,
          keywords: keys.isNotEmpty
              ? keys.take(5).join(', ')
              : (isStatic ? '常驻设定' : ''),
          exceedsBudget:
              e.enabled && !e.ignoreBudget && !unlimited && tok > tokenBudget,
        ),
      );
    }

    if (!unlimited && staticTok > tokenBudget) {
      issues.add(
        WorldbookDiagnosticIssue(
          severity: 'error',
          code: 'static_exceeds_budget',
          title: '常驻设定总计约 $staticTok tok，已超单书预算（$tokenBudget tok）',
          detail: '将直接挤压动态词条导致漏读。',
          suggestion: '提高本书 Token 预算至 16384 或设为 0（不限额）。',
        ),
      );
    }

    heavy.sort((a, b) => b.tokens.compareTo(a.tokens));
    final errCnt = issues.where((i) => i.isError).length;
    final warnCnt = issues.where((i) => i.isWarning).length;
    final score = (100 - errCnt * 22 - warnCnt * 8).clamp(0, 100);
    final status =
        errCnt > 0 ? 'error' : (warnCnt > 0 ? 'warning' : 'healthy');

    return WorldbookDiagnosticReport(
      worldbookId: bookId,
      title: title,
      score: score,
      status: status,
      totalEntries: entries.length,
      enabledEntries: enabledCnt,
      disabledEntries: disabledCnt,
      staticCount: staticCnt,
      staticTokens: staticTok,
      dynamicCount: dynCnt,
      dynamicTokens: dynTok,
      totalTokens: staticTok + dynTok,
      tokenBudget: tokenBudget,
      scanDepth: scanDepth,
      bookLoadMode: bookLoadMode,
      recursive: recursive,
      maxSingleEntryTokens: maxTok,
      maxSingleEntryTitle: maxTitle,
      maxSingleEntryId: maxId,
      errorCount: errCnt,
      warningCount: warnCnt,
      issues: issues,
      topHeavyEntries: heavy.take(10).toList(),
    );
  }

  Future<WorldbookSimulationResult> simulateWorldbook(
    WorldbookPackageModel book, {
    required String scanText,
    String bookLoadMode = 'hybrid',
    int maxRecursionDepth = 2,
    int tokenBudget = 16384,
    List<WorldbookEntryModel>? entriesOverride,
  }) async {
    final sourceEntries = entriesOverride ?? book.entries;
    if (TavernApiClient.instance.hasToken) {
      try {
        final res = await TavernApiClient.instance.postJson(
          '/api/worldbooks/${book.id}/simulate',
          {
            'scanText': scanText,
            'bookLoadMode': bookLoadMode,
            'maxRecursionDepth': maxRecursionDepth,
            'tokenBudget': tokenBudget,
            if (sourceEntries.isNotEmpty)
              'entries': sourceEntries.map((e) => e.toApiJson()).toList(),
          },
        );
        return WorldbookSimulationResult.fromJson(res);
      } catch (_) {}
    }
    {
      // 本地或离线演示世界书时执行轻量本地干跑回退
      final lowerScan = scanText.toLowerCase();
      final matched = <WorldbookSimulatedEntry>[];
      var staticCnt = 0;
      var dynamicCnt = 0;
      var tokens = 0;
      for (final e in sourceEntries) {
        if (!e.enabled) continue;
        final isStatic = bookLoadMode == 'constant' ||
            (bookLoadMode == 'hybrid' && e.isConstant);
        final approxTok = e.estimatedTokens;
        if (isStatic) {
          staticCnt++;
          tokens += approxTok;
          matched.add(WorldbookSimulatedEntry(
            id: e.id,
            title: e.title,
            zone: 'static',
            matchedKeyword: '常驻加载',
            recursionDepth: 0,
            tokens: approxTok,
            chars: e.content.length,
            excerpt: e.content.length > 140
                ? '${e.content.substring(0, 140)}…'
                : e.content,
          ));
          continue;
        }
        final keys = e.keywords
            .replaceAll('，', ',')
            .split(',')
            .map((k) => k.trim())
            .where((k) => k.isNotEmpty)
            .toList();
        final hit = keys.firstWhere(
          (k) => lowerScan.contains(k.toLowerCase()),
          orElse: () => '',
        );
        if (hit.isNotEmpty) {
          dynamicCnt++;
          tokens += approxTok;
          matched.add(WorldbookSimulatedEntry(
            id: e.id,
            title: e.title,
            zone: 'dynamic',
            matchedKeyword: hit,
            recursionDepth: 0,
            tokens: approxTok,
            chars: e.content.length,
            excerpt: e.content.length > 140
                ? '${e.content.substring(0, 140)}…'
                : e.content,
          ));
        }
      }
      return WorldbookSimulationResult(
        matchedEntries: matched,
        skippedEntries: const [],
        staticCount: staticCnt,
        dynamicCount: dynamicCnt,
        totalEntries: sourceEntries.length,
        estimatedTokens: tokens,
        tokenBudget: tokenBudget,
      );
    }
  }

  static List<WorldbookEntryModel>? tryParseSillyTavernLorebookJson(
    String rawJson,
  ) {
    return parseSillyTavernWorldbook(rawJson)?.entries;
  }
}

final worldbookLibraryProvider =
    NotifierProvider<WorldbookLibraryNotifier, WorldbookLibraryState>(
  WorldbookLibraryNotifier.new,
);
