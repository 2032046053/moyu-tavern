import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/network/tavern_api_client.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../domain/worldbook_package.dart';

const List<WorldbookPackageModel> _initialWorldbooks = [
  WorldbookPackageModel(
    id: 'wb_sakura_live',
    title: '音律联觉 · 地下乐队偶像企划书',
    author: '墨屿馆长',
    summary:
        '收录地下Livehouse演出生态、乐队排练日常、幕后庆功宴事件与专属好感演出彩蛋，下载即可解锁配套新角色「星野 奏」！',
    coverAsset: TavernPortraitImage.sakuraBanner,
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
      portraitAssetOrUrl: TavernPortraitImage.sakuraBanner,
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
  });

  final List<WorldbookPackageModel> catalog;
  final Map<String, Set<String>> downloadedByUser;

  bool isDownloaded(String userId, String bookId) {
    return downloadedByUser[userId]?.contains(bookId) ?? false;
  }

  List<WorldbookPackageModel> booksForUser(String userId) {
    final owned = downloadedByUser[userId] ?? const <String>{};
    return catalog.where((b) => owned.contains(b.id)).toList();
  }

  WorldbookLibraryState copyWith({
    List<WorldbookPackageModel>? catalog,
    Map<String, Set<String>>? downloadedByUser,
  }) {
    return WorldbookLibraryState(
      catalog: catalog ?? this.catalog,
      downloadedByUser: downloadedByUser ?? this.downloadedByUser,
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
            return WorldbookEntryModel(
              id: (e['id'] ?? '').toString(),
              title: (e['title'] ?? '设定').toString(),
              keywords: (e['keywords'] ?? '常驻设定').toString(),
              content: (e['content'] ?? '').toString(),
              isConstant: e['isConstant'] == true,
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
        lorebookCount: entries.length,
        lastMessagePreview: (bc['tagline'] ?? '').toString(),
        lastActiveLabel: '世界书解锁',
        portraitAssetOrUrl: (bc['portrait_url'] ?? '').toString().isEmpty
            ? TavernPortraitImage.sakuraBanner
            : bc['portrait_url'].toString(),
      );
    }

    final cover = (j['coverUrl'] ?? '').toString().trim();
    return WorldbookPackageModel(
      id: (j['id'] ?? '').toString(),
      title: (j['title'] ?? '未命名世界书').toString(),
      author: (j['author'] ?? '墨屿馆长').toString(),
      summary: (j['summary'] ?? '').toString(),
      coverAsset: cover.isEmpty ? TavernPortraitImage.sakuraBanner : cover,
      accentColor: parseHexColor((j['accentHex'] ?? '#FB7299').toString()),
      tags: tags,
      entries: entries,
      downloadsCount: (j['downloadsCount'] as num?)?.toInt() ?? 0,
      bundledCharacter: bundled,
    );
  }

  Future<void> syncFromServer() async {
    if (!TavernApiClient.instance.hasToken) return;
    final userId = ref.read(authControllerProvider).user?.id;
    if (userId == null) return;

    try {
      final res = await TavernApiClient.instance.getJson('/api/worldbooks');
      final list = res['worldbooks'];
      if (list is List && list.isNotEmpty) {
        final ownedSet = <String>{};
        final books = <WorldbookPackageModel>[];
        for (final item in list.whereType<Map<String, dynamic>>()) {
          final model = _fromServerJson(item);
          books.add(model);
          if (item['isDownloaded'] == true) {
            ownedSet.add(model.id);
          }
        }
        state = state.copyWith(
          catalog: books,
          downloadedByUser: {
            ...state.downloadedByUser,
            userId: ownedSet,
          },
        );
      }
    } catch (_) {}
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

  Future<void> publishNewWorldbook({
    required WorldbookPackageModel newBook,
    required String creatorUserId,
  }) async {
    if (TavernApiClient.instance.hasToken) {
      try {
        final bc = newBook.bundledCharacter;
        final res = await TavernApiClient.instance.postJson(
          '/api/worldbooks',
          {
            'title': newBook.title,
            'summary': newBook.summary,
            'coverUrl': newBook.coverAsset,
            'accentHex': colorToHex(newBook.accentColor),
            'tags': newBook.tags,
            'entries': newBook.entries
                .map(
                  (e) => {
                    'id': e.id,
                    'title': e.title,
                    'keywords': e.keywords,
                    'content': e.content,
                    'isConstant': e.isConstant,
                  },
                )
                .toList(),
            if (bc != null)
              'bundledCharacter': {
                'name': bc.name,
                'title': bc.title,
                'openingMessage': bc.openingMessage,
                'systemPersona': bc.systemPersona,
                'accentHex': colorToHex(bc.accentColor),
                'portraitUrl': bc.portraitAssetOrUrl ?? newBook.coverAsset,
              },
          },
        );
        if (res['worldbook'] is Map<String, dynamic>) {
          await syncFromServer();
          await ref.read(characterListProvider.notifier).syncFromServer();
          return;
        }
      } catch (_) {}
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

  static List<WorldbookEntryModel>? tryParseSillyTavernLorebookJson(
    String rawJson,
  ) {
    try {
      final decoded = jsonDecode(rawJson);
      if (decoded is! Map<String, dynamic>) return null;
      final entriesRaw = decoded['entries'];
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
        final comment = (item['comment'] ?? item['name'] ?? '词条 ${i + 1}')
            .toString()
            .trim();
        final content = (item['content'] ?? '').toString().trim();
        if (content.isEmpty) continue;

        final keysRaw = item['key'] ?? item['keys'];
        final keys = keysRaw is List
            ? keysRaw.map((k) => k.toString().trim()).join(', ')
            : (keysRaw ?? '常驻').toString();
        final constant = item['constant'] == true;

        result.add(
          WorldbookEntryModel(
            id: 'imp_${DateTime.now().microsecondsSinceEpoch}_${i++}',
            title: comment.isEmpty ? '词条 $i' : comment,
            keywords: keys.isEmpty ? '常驻触发' : keys,
            content: content,
            isConstant: constant,
          ),
        );
      }
      return result.isEmpty ? null : result;
    } catch (_) {
      return null;
    }
  }
}

final worldbookLibraryProvider =
    NotifierProvider<WorldbookLibraryNotifier, WorldbookLibraryState>(
  WorldbookLibraryNotifier.new,
);
