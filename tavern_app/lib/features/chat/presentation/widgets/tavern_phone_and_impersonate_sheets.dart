import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../../core/network/tavern_api_client.dart';
import '../../../../core/theme/tavern_theme.dart';

// ═══════════════════════════════════════════════════════════════════
// 1. 数据模型与统一 API 客户端（偷看 TA 的手机 / AI 替身代写 / 剧情无缝续写）
// ═══════════════════════════════════════════════════════════════════

@immutable
class PhoneChatBubble {
  const PhoneChatBubble({
    required this.sender,
    required this.text,
  });

  final String sender; // 'self' | 'other'
  final String text;

  factory PhoneChatBubble.fromJson(Map<String, dynamic> json) {
    return PhoneChatBubble(
      sender: (json['sender'] ?? 'other').toString() == 'self' ? 'self' : 'other',
      text: (json['text'] ?? '').toString(),
    );
  }
}

@immutable
class PhoneChatThread {
  const PhoneChatThread({
    required this.contactName,
    required this.relation,
    required this.unread,
    required this.lastTime,
    required this.messages,
  });

  final String contactName;
  final String relation;
  final int unread;
  final String lastTime;
  final List<PhoneChatBubble> messages;

  factory PhoneChatThread.fromJson(Map<String, dynamic> json) {
    final rawMsgs = json['messages'];
    return PhoneChatThread(
      contactName: (json['contactName'] ?? '联系人').toString(),
      relation: (json['relation'] ?? '好友').toString(),
      unread: (json['unread'] is num) ? (json['unread'] as num).toInt() : 0,
      lastTime: (json['lastTime'] ?? '刚刚').toString(),
      messages: rawMsgs is List
          ? rawMsgs
              .whereType<Map>()
              .map((e) => PhoneChatBubble.fromJson(Map<String, dynamic>.from(e)))
              .where((m) => m.text.trim().isNotEmpty)
              .toList()
          : const <PhoneChatBubble>[],
    );
  }
}

@immutable
class PhoneSearchEntry {
  const PhoneSearchEntry({
    required this.query,
    required this.time,
    required this.tag,
  });

  final String query;
  final String time;
  final String tag;

  factory PhoneSearchEntry.fromJson(Map<String, dynamic> json) {
    return PhoneSearchEntry(
      query: (json['query'] ?? '').toString(),
      time: (json['time'] ?? '刚刚').toString(),
      tag: (json['tag'] ?? '搜索').toString(),
    );
  }
}

@immutable
class PhoneNoteEntry {
  const PhoneNoteEntry({
    required this.title,
    required this.body,
    required this.pinned,
    required this.date,
  });

  final String title;
  final String body;
  final bool pinned;
  final String date;

  factory PhoneNoteEntry.fromJson(Map<String, dynamic> json) {
    return PhoneNoteEntry(
      title: (json['title'] ?? '备忘录').toString(),
      body: (json['body'] ?? '').toString(),
      pinned: json['pinned'] == true,
      date: (json['date'] ?? '今天').toString(),
    );
  }
}

@immutable
class PhoneCartItem {
  const PhoneCartItem({
    required this.title,
    required this.price,
    required this.note,
    required this.emoji,
  });

  final String title;
  final String price;
  final String note;
  final String emoji;

  factory PhoneCartItem.fromJson(Map<String, dynamic> json) {
    return PhoneCartItem(
      title: (json['title'] ?? '').toString(),
      price: (json['price'] ?? '¥58').toString(),
      note: (json['note'] ?? '').toString(),
      emoji: (json['emoji'] ?? '🛍️').toString(),
    );
  }
}

@immutable
class PhonePeekSnapshot {
  const PhonePeekSnapshot({
    required this.clock,
    required this.battery,
    required this.signalLabel,
    required this.userRemark,
    required this.lockNote,
    required this.wallpaperMood,
    required this.chats,
    required this.searches,
    required this.notes,
    required this.cart,
    this.source = 'fallback',
  });

  final String clock;
  final int battery;
  final String signalLabel;
  final String userRemark;
  final String lockNote;
  final String wallpaperMood;
  final List<PhoneChatThread> chats;
  final List<PhoneSearchEntry> searches;
  final List<PhoneNoteEntry> notes;
  final List<PhoneCartItem> cart;
  final String source;

  factory PhonePeekSnapshot.fromJson(
    Map<String, dynamic> json, {
    String source = 'llm',
  }) {
    final rawChats = json['chats'];
    final rawSearches = json['searches'];
    final rawNotes = json['notes'];
    final rawCart = json['cart'];
    return PhonePeekSnapshot(
      clock: (json['clock'] ?? '22:18').toString(),
      battery: (json['battery'] is num)
          ? (json['battery'] as num).toInt().clamp(5, 100)
          : 82,
      signalLabel: (json['signalLabel'] ?? '5G').toString(),
      userRemark: (json['userRemark'] ?? '特别关心').toString(),
      lockNote: (json['lockNote'] ?? '').toString(),
      wallpaperMood: (json['wallpaperMood'] ?? '微光夜色').toString(),
      chats: rawChats is List
          ? rawChats
              .whereType<Map>()
              .map((e) => PhoneChatThread.fromJson(Map<String, dynamic>.from(e)))
              .toList()
          : const <PhoneChatThread>[],
      searches: rawSearches is List
          ? rawSearches
              .whereType<Map>()
              .map((e) => PhoneSearchEntry.fromJson(Map<String, dynamic>.from(e)))
              .where((s) => s.query.trim().isNotEmpty)
              .toList()
          : const <PhoneSearchEntry>[],
      notes: rawNotes is List
          ? rawNotes
              .whereType<Map>()
              .map((e) => PhoneNoteEntry.fromJson(Map<String, dynamic>.from(e)))
              .where((n) => n.title.trim().isNotEmpty)
              .toList()
          : const <PhoneNoteEntry>[],
      cart: rawCart is List
          ? rawCart
              .whereType<Map>()
              .map((e) => PhoneCartItem.fromJson(Map<String, dynamic>.from(e)))
              .where((c) => c.title.trim().isNotEmpty)
              .toList()
          : const <PhoneCartItem>[],
      source: source,
    );
  }
}

class TavernPlayExtrasApi {
  TavernPlayExtrasApi._();
  static final TavernPlayExtrasApi instance = TavernPlayExtrasApi._();

  static PhonePeekSnapshot buildLocalFallbackPhone({
    required String characterName,
    String userName = '旅人',
    int affinity = 72,
    String location = '',
    String mood = '',
  }) {
    final loc = location.trim().isNotEmpty ? location.trim() : '酒馆窗边';
    final moodTxt = mood.trim().isNotEmpty ? mood.trim() : '微醺心跳';
    final remark = affinity >= 85
        ? '♡ 特别关心 $userName'
        : (affinity >= 70 ? '某位笨蛋($userName)' : '$userName（有点意思）');
    final now = DateTime.now();
    final clock =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    return PhonePeekSnapshot(
      clock: clock,
      battery: 76 + (affinity % 20),
      signalLabel: '5G 墨屿讯号',
      userRemark: remark,
      lockNote: '嘴上不说，其实一直在等你回消息',
      wallpaperMood: moodTxt,
      chats: [
        PhoneChatThread(
          contactName: '闺蜜 小栗',
          relation: '私密吐槽',
          unread: 2,
          lastTime: '刚刚',
          messages: [
            PhoneChatBubble(
              sender: 'other',
              text: '喂喂，你刚才和$userName在$loc聊什么呢，半天不回我！',
            ),
            const PhoneChatBubble(
              sender: 'self',
              text: '才没有！只是某人突然靠那么近，我差点没绷住表情……',
            ),
            const PhoneChatBubble(
              sender: 'other',
              text: '哈哈哈哈耳朵肯定红透了吧，快坦白打算怎么反撩！',
            ),
          ],
        ),
        PhoneChatThread(
          contactName: '酒馆掌柜',
          relation: '常客联络',
          unread: 0,
          lastTime: '30分钟前',
          messages: [
            const PhoneChatBubble(
              sender: 'self',
              text: '老板，今晚的桂花热红酒能不能帮我多留两杯？',
            ),
            PhoneChatBubble(
              sender: 'other',
              text: '早留好啦，顺便多备了一份给$userName，慢慢聊不急。',
            ),
          ],
        ),
      ],
      searches: [
        PhoneSearchEntry(
          query: '怎么自然地让$userName多留一会儿不显刻意',
          time: '10分钟前',
          tag: '秘密心事',
        ),
        const PhoneSearchEntry(
          query: '被突然摸头心跳太快怎么装作很镇定',
          time: '25分钟前',
          tag: '急救指南',
        ),
        const PhoneSearchEntry(
          query: '夜里降温适合送什么贴心又不夸张的小礼物',
          time: '1小时前',
          tag: '悄悄筹备',
        ),
        PhoneSearchEntry(
          query: '$characterName 如何维持高冷人设不破功',
          time: '今天',
          tag: '人设维护',
        ),
      ],
      notes: [
        PhoneNoteEntry(
          title: '关于 $userName 的小观察',
          body: '1. 嘴硬的时候眼睛会悄悄弯起来。\n2. 下次在$loc见面记得先准备温热的饮品。\n3. 绝对不能被本人发现这条备忘录。',
          pinned: true,
          date: '今天更新',
        ),
        const PhoneNoteEntry(
          title: '私心愿望清单',
          body: '想在落雨的晚上一起听完整张黑胶唱片，再拍一张只有我们知道暗号的拍立得。',
          pinned: false,
          date: '本周',
        ),
      ],
      cart: [
        PhoneCartItem(
          title: '手工焦糖烤布蕾礼盒（双人份）',
          price: '¥68',
          note: '想和$userName一人一半',
          emoji: '🍮',
        ),
        const PhoneCartItem(
          title: '星纹防风暖手小炉',
          price: '¥129',
          note: '夜里起风时偷偷塞过去',
          emoji: '🔥',
        ),
        const PhoneCartItem(
          title: '限定草莓气泡水 6 瓶装',
          price: '¥42',
          note: '提前放进小冰箱冰好',
          emoji: '🍓',
        ),
      ],
    );
  }

  Future<PhonePeekSnapshot> fetchPhonePeek({
    required String characterId,
    required String characterName,
    String recentContext = '',
    int? affinity,
    String location = '',
    String mood = '',
    String userName = '旅人',
  }) async {
    final fallback = buildLocalFallbackPhone(
      characterName: characterName,
      userName: userName,
      affinity: affinity ?? 72,
      location: location,
      mood: mood,
    );
    if (!TavernApiClient.instance.hasToken) return fallback;
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/play/phone-peek',
        {
          'characterId': characterId,
          'recentContext': recentContext.length > 1800
              ? recentContext.substring(recentContext.length - 1800)
              : recentContext,
          if (affinity != null) 'affinity': affinity,
          'location': location,
          'mood': mood,
        },
        timeout: const Duration(seconds: 45),
      );
      final phoneMap = res['phone'];
      if (phoneMap is Map) {
        return PhonePeekSnapshot.fromJson(
          Map<String, dynamic>.from(phoneMap),
          source: (res['source'] ?? 'llm').toString(),
        );
      }
    } catch (_) {}
    return fallback;
  }

  static String buildLocalFallbackImpersonate({
    required String characterName,
    required String style,
    String draftHint = '',
  }) {
    final hint = draftHint.trim();
    if (hint.isNotEmpty) {
      return '*我顺着思绪轻轻抬眼看向$characterName，语气温和却格外认真* 「$hint……嗯，我是认真的。」';
    }
    return switch (style) {
      'bold' =>
        '*我直视着$characterName略显闪躲的视线，微微俯身拉近距离，语气低沉笃定* 「别绕弯子了，把你此刻真正想说的话告诉我吧。」',
      'playful' =>
        '*我故意拖长了尾音，顺手把温热的杯子往$characterName手边轻轻一推，眼底藏着笑意* 「怎么感觉某人嘴上说着不在意，耳朵尖却比刚才更红了？」',
      'literary' =>
        '*窗外细碎的光影顺着桌沿缓缓挪移，我静静看着眼前的$characterName，在片刻柔和的沉默后轻声开口* 「如果今晚的时间能走得慢一点，我想把你此刻的神情记得更清楚些。」',
      _ =>
        '*我放慢呼吸，轻轻朝$characterName走近半步，目光柔和地望进你的眼睛* 「不用勉强自己装作没事……不管接下来发生什么，我都会陪在你这边。」',
    };
  }

  Future<({String content, String source})> fetchImpersonate({
    required String characterId,
    required String characterName,
    required String style,
    String recentContext = '',
    String draftHint = '',
  }) async {
    final fallback = buildLocalFallbackImpersonate(
      characterName: characterName,
      style: style,
      draftHint: draftHint,
    );
    if (!TavernApiClient.instance.hasToken) {
      return (content: fallback, source: 'fallback');
    }
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/play/impersonate',
        {
          'characterId': characterId,
          'recentContext': recentContext.length > 2200
              ? recentContext.substring(recentContext.length - 2200)
              : recentContext,
          'style': style,
          'draftHint': draftHint.trim(),
        },
        timeout: const Duration(seconds: 38),
      );
      final text = (res['content'] ?? '').toString().trim();
      if (text.isNotEmpty) {
        return (content: text, source: (res['source'] ?? 'llm').toString());
      }
    } catch (_) {}
    return (content: fallback, source: 'fallback');
  }

  Future<({String continuation, String source})> fetchContinueStory({
    required String characterId,
    required String characterName,
    required String messageContent,
    String recentContext = '',
    String directionHint = '',
  }) async {
    final fallback =
        '空气安静了片刻，$characterName垂下眼帘轻轻理了理袖口，又悄悄抬眸望向你，眼底的光比方才更柔和了半分。'
        '「……别光站着看我呀，刚才说到一半的事，我还等着你的下文呢。」';
    if (!TavernApiClient.instance.hasToken) {
      return (continuation: fallback, source: 'fallback');
    }
    try {
      final res = await TavernApiClient.instance.postJson(
        '/api/play/continue-story',
        {
          'characterId': characterId,
          'messageContent': messageContent,
          'recentContext': recentContext.length > 1400
              ? recentContext.substring(recentContext.length - 1400)
              : recentContext,
          'directionHint': directionHint.trim(),
        },
        timeout: const Duration(seconds: 48),
      );
      final cont = (res['continuation'] ?? '').toString().trim();
      if (cont.isNotEmpty) {
        return (
          continuation: cont,
          source: (res['source'] ?? 'llm').toString(),
        );
      }
    } catch (_) {}
    return (continuation: fallback, source: 'fallback');
  }
}

// ═══════════════════════════════════════════════════════════════════
// 2. 「📱 偷看 TA 的手机」拟真琉璃手机壳弹窗（零遮挡按需弹起）
// ═══════════════════════════════════════════════════════════════════

Future<void> showCharacterPhonePeekSheet(
  BuildContext context, {
  required String characterId,
  required String characterName,
  required Color accentColor,
  String recentContext = '',
  int? affinity,
  String location = '',
  String mood = '',
  String userName = '旅人',
  required ValueChanged<String> onMentionInChat,
  PhonePeekSnapshot? initialSnapshot,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _CharacterPhonePeekSheet(
      characterId: characterId,
      characterName: characterName,
      accentColor: accentColor,
      recentContext: recentContext,
      affinity: affinity,
      location: location,
      mood: mood,
      userName: userName,
      onMentionInChat: onMentionInChat,
      initialSnapshot: initialSnapshot,
    ),
  );
}

class _CharacterPhonePeekSheet extends StatefulWidget {
  const _CharacterPhonePeekSheet({
    required this.characterId,
    required this.characterName,
    required this.accentColor,
    required this.recentContext,
    required this.affinity,
    required this.location,
    required this.mood,
    required this.userName,
    required this.onMentionInChat,
    this.initialSnapshot,
  });

  final String characterId;
  final String characterName;
  final Color accentColor;
  final String recentContext;
  final int? affinity;
  final String location;
  final String mood;
  final String userName;
  final ValueChanged<String> onMentionInChat;
  final PhonePeekSnapshot? initialSnapshot;

  @override
  State<_CharacterPhonePeekSheet> createState() =>
      _CharacterPhonePeekSheetState();
}

class _CharacterPhonePeekSheetState extends State<_CharacterPhonePeekSheet> {
  PhonePeekSnapshot? _snapshot;
  bool _loading = false;
  int _activeApp = 0; // 0=私信, 1=搜索, 2=备忘录, 3=购物车
  int? _openedThreadIndex;

  @override
  void initState() {
    super.initState();
    if (widget.initialSnapshot != null) {
      _snapshot = widget.initialSnapshot;
    } else {
      unawaited(_loadPhone());
    }
  }

  Future<void> _loadPhone() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _openedThreadIndex = null;
    });
    final res = await TavernPlayExtrasApi.instance.fetchPhonePeek(
      characterId: widget.characterId,
      characterName: widget.characterName,
      recentContext: widget.recentContext,
      affinity: widget.affinity,
      location: widget.location,
      mood: widget.mood,
      userName: widget.userName,
    );
    if (!mounted) return;
    setState(() {
      _snapshot = res;
      _loading = false;
    });
  }

  void _triggerMention(String snippet) {
    HapticFeedback.selectionClick();
    Navigator.of(context).pop();
    widget.onMentionInChat(snippet);
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final accent = widget.accentColor;
    final screenH = MediaQuery.sizeOf(context).height;
    final phone = _snapshot;

    return SafeArea(
      top: false,
      child: Center(
        heightFactor: 1,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 420,
            maxHeight: screenH * 0.88,
          ),
          child: Container(
            key: const Key('character_phone_peek_sheet'),
            margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            decoration: BoxDecoration(
              color: tokens.isDark
                  ? const Color(0xFF101322).withValues(alpha: 0.98)
                  : const Color(0xFFFDFBFE).withValues(alpha: 0.98),
              borderRadius: BorderRadius.circular(32),
              border: Border.all(
                color: accent.withValues(alpha: 0.55),
                width: 2.2,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.36),
                  blurRadius: 30,
                  offset: const Offset(0, 12),
                ),
              ],
            ),
            clipBehavior: Clip.antiAlias,
            child: Material(
              type: MaterialType.transparency,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // 手机顶部灵动岛 + 状态栏
                  Container(
                    padding: const EdgeInsets.fromLTRB(16, 10, 10, 8),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          accent.withValues(alpha: tokens.isDark ? 0.24 : 0.14),
                          Colors.transparent,
                        ],
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          children: [
                            Text(
                              phone?.clock ?? '22:18',
                              style: TextStyle(
                                fontSize: 12.2,
                                fontWeight: FontWeight.w800,
                                color: tokens.primaryText,
                              ),
                            ),
                            const Spacer(),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                                vertical: 3,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withValues(alpha: 0.82),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: accent,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    '${widget.characterName} 的手机',
                                    style: const TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.white,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const Spacer(),
                            Icon(
                              Icons.battery_5_bar_rounded,
                              size: 15,
                              color: tokens.secondaryText,
                            ),
                            Text(
                              '${phone?.battery ?? 84}%',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        // 锁屏备注条 + 刷新 / 关闭
                        Row(
                          children: [
                            Expanded(
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: tokens.primaryText
                                      .withValues(alpha: 0.05),
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: accent.withValues(alpha: 0.24),
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      '给你的备注：${phone?.userRemark ?? '加载中…'}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 11.8,
                                        fontWeight: FontWeight.w800,
                                        color: accent,
                                      ),
                                    ),
                                    if ((phone?.lockNote ?? '').isNotEmpty)
                                      Text(
                                        phone!.lockNote,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: tokens.secondaryText,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 4),
                            IconButton(
                              key: const Key('phone_peek_refresh_btn'),
                              tooltip: '根据最新剧情重新偷看',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                width: 32,
                                height: 32,
                              ),
                              onPressed: _loading ? null : _loadPhone,
                              icon: _loading
                                  ? SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: accent,
                                      ),
                                    )
                                  : Icon(
                                      Icons.refresh_rounded,
                                      size: 18,
                                      color: tokens.secondaryText,
                                    ),
                            ),
                            IconButton(
                              tooltip: '悄悄放回手机',
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints.tightFor(
                                width: 32,
                                height: 32,
                              ),
                              onPressed: () => Navigator.of(context).pop(),
                              icon: Icon(
                                Icons.close_rounded,
                                size: 18,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  Divider(height: 1, color: tokens.glassBorder),

                  // 手机主屏内容区
                  Flexible(
                    child: _loading && phone == null
                        ? Padding(
                            padding: const EdgeInsets.symmetric(vertical: 42),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                CircularProgressIndicator(color: accent),
                                const SizedBox(height: 12),
                                Text(
                                  '正在趁 ${widget.characterName} 不注意瞄一眼屏幕…',
                                  style: TextStyle(
                                    fontSize: 12.6,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          )
                        : SingleChildScrollView(
                            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
                            child: _buildActiveAppBody(
                              tokens,
                              accent,
                              phone!,
                            ),
                          ),
                  ),

                  Divider(height: 1, color: tokens.glassBorder),
                  // 手机底部 4 大原生 App Dock
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceAround,
                      children: [
                        _PhoneDockItem(
                          key: const Key('phone_tab_chats'),
                          emoji: '💬',
                          label: '私信',
                          badgeCount: phone == null
                              ? 0
                              : phone.chats.fold<int>(
                                  0,
                                  (sum, t) => sum + t.unread,
                                ),
                          selected: _activeApp == 0,
                          accent: accent,
                          onTap: () => setState(() {
                            _activeApp = 0;
                            _openedThreadIndex = null;
                          }),
                        ),
                        _PhoneDockItem(
                          key: const Key('phone_tab_searches'),
                          emoji: '🔍',
                          label: '搜索',
                          selected: _activeApp == 1,
                          accent: accent,
                          onTap: () => setState(() => _activeApp = 1),
                        ),
                        _PhoneDockItem(
                          key: const Key('phone_tab_notes'),
                          emoji: '📝',
                          label: '备忘录',
                          selected: _activeApp == 2,
                          accent: accent,
                          onTap: () => setState(() => _activeApp = 2),
                        ),
                        _PhoneDockItem(
                          key: const Key('phone_tab_cart'),
                          emoji: '🛍️',
                          label: '购物车',
                          selected: _activeApp == 3,
                          accent: accent,
                          onTap: () => setState(() => _activeApp = 3),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActiveAppBody(
    TavernThemeTokens tokens,
    Color accent,
    PhonePeekSnapshot phone,
  ) {
    return switch (_activeApp) {
      0 => _buildChatsApp(tokens, accent, phone),
      1 => _buildSearchesApp(tokens, accent, phone),
      2 => _buildNotesApp(tokens, accent, phone),
      _ => _buildCartApp(tokens, accent, phone),
    };
  }

  Widget _buildChatsApp(
    TavernThemeTokens tokens,
    Color accent,
    PhonePeekSnapshot phone,
  ) {
    if (_openedThreadIndex != null &&
        _openedThreadIndex! >= 0 &&
        _openedThreadIndex! < phone.chats.length) {
      final thread = phone.chats[_openedThreadIndex!];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              TextButton.icon(
                style: TextButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => setState(() => _openedThreadIndex = null),
                icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 13),
                label: Text(
                  thread.contactName,
                  style: const TextStyle(
                    fontSize: 12.6,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const Spacer(),
              TextButton(
                key: const Key('phone_mention_chat_btn'),
                style: TextButton.styleFrom(
                  foregroundColor: accent,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 30),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: () => _triggerMention(
                  '*不经意瞥见${widget.characterName}亮起的手机屏，正好停在与「${thread.contactName}」的聊天界面，忍不住扬了扬眉* 「刚才是不是有人在手机里偷偷说我坏话呢？」',
                ),
                child: const Text(
                  '💬 剧情提起',
                  style: TextStyle(fontSize: 11.8, fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final b in thread.messages) ...[
            Align(
              alignment: b.sender == 'self'
                  ? Alignment.centerRight
                  : Alignment.centerLeft,
              child: Container(
                constraints: const BoxConstraints(maxWidth: 270),
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: b.sender == 'self'
                      ? accent.withValues(alpha: tokens.isDark ? 0.30 : 0.18)
                      : tokens.primaryText.withValues(alpha: 0.06),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  b.text,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: tokens.primaryText,
                  ),
                ),
              ),
            ),
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < phone.chats.length; i++) ...[
          InkWell(
            key: Key('phone_chat_thread_$i'),
            borderRadius: BorderRadius.circular(14),
            onTap: () => setState(() => _openedThreadIndex = i),
            child: Container(
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: tokens.primaryText.withValues(alpha: 0.045),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: tokens.glassBorder),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    radius: 19,
                    backgroundColor: accent.withValues(alpha: 0.18),
                    child: Text(
                      phone.chats[i].contactName.isNotEmpty
                          ? phone.chats[i].contactName.characters.first
                          : '友',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: accent,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                phone.chats[i].contactName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.0,
                                  fontWeight: FontWeight.w800,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                            Text(
                              phone.chats[i].lastTime,
                              style: TextStyle(
                                fontSize: 10.6,
                                color: tokens.secondaryText,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Text(
                          phone.chats[i].messages.isNotEmpty
                              ? phone.chats[i].messages.last.text
                              : '（暂无消息）',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.8,
                            color: tokens.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (phone.chats[i].unread > 0) ...[
                    const SizedBox(width: 6),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEF4444),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '${phone.chats[i].unread}',
                        style: const TextStyle(
                          fontSize: 10.4,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (i != phone.chats.length - 1) const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _buildSearchesApp(
    TavernThemeTokens tokens,
    Color accent,
    PhonePeekSnapshot phone,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < phone.searches.length; i++) ...[
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            decoration: BoxDecoration(
              color: tokens.primaryText.withValues(alpha: 0.045),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: tokens.glassBorder),
            ),
            child: Row(
              children: [
                Icon(Icons.search_rounded, size: 17, color: accent),
                const SizedBox(width: 9),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        phone.searches[i].query,
                        style: TextStyle(
                          fontSize: 12.6,
                          fontWeight: FontWeight.w700,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        '${phone.searches[i].tag}  ${phone.searches[i].time}',
                        style: TextStyle(
                          fontSize: 10.8,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  key: Key('phone_mention_search_$i'),
                  style: TextButton.styleFrom(
                    foregroundColor: accent,
                    padding: const EdgeInsets.symmetric(horizontal: 7),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => _triggerMention(
                    '*瞥见手机浏览器里还没关掉的搜索框，忍俊不禁地看向${widget.characterName}* 「刚才偷偷查了「${phone.searches[i].query}」……嗯？要不要我亲自回答你？」',
                  ),
                  child: const Text(
                    '提起',
                    style: TextStyle(fontSize: 11.8, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
          if (i != phone.searches.length - 1) const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _buildNotesApp(
    TavernThemeTokens tokens,
    Color accent,
    PhonePeekSnapshot phone,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < phone.notes.length; i++) ...[
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: phone.notes[i].pinned
                  ? accent.withValues(alpha: tokens.isDark ? 0.14 : 0.08)
                  : tokens.primaryText.withValues(alpha: 0.045),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: phone.notes[i].pinned
                    ? accent.withValues(alpha: 0.42)
                    : tokens.glassBorder,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (phone.notes[i].pinned)
                      Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: Icon(
                          Icons.push_pin_rounded,
                          size: 14,
                          color: accent,
                        ),
                      ),
                    Expanded(
                      child: Text(
                        phone.notes[i].title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.0,
                          fontWeight: FontWeight.w800,
                          color: tokens.primaryText,
                        ),
                      ),
                    ),
                    Text(
                      phone.notes[i].date,
                      style: TextStyle(
                        fontSize: 10.6,
                        color: tokens.secondaryText,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  phone.notes[i].body,
                  style: TextStyle(
                    fontSize: 12.2,
                    height: 1.5,
                    color: tokens.secondaryText,
                  ),
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    key: Key('phone_mention_note_$i'),
                    style: TextButton.styleFrom(
                      foregroundColor: accent,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 28),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => _triggerMention(
                      '*想起刚才不经意扫到的备忘录标题「${phone.notes[i].title}」，眼底染上温柔的笑意望向${widget.characterName}* 「说起来，你是不是偷偷记了什么关于我的小秘密？」',
                    ),
                    child: const Text(
                      '💬 在剧情里提起',
                      style: TextStyle(fontSize: 11.6, fontWeight: FontWeight.w700),
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (i != phone.notes.length - 1) const SizedBox(height: 8),
        ],
      ],
    );
  }

  Widget _buildCartApp(
    TavernThemeTokens tokens,
    Color accent,
    PhonePeekSnapshot phone,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < phone.cart.length; i++) ...[
          Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
            decoration: BoxDecoration(
              color: tokens.primaryText.withValues(alpha: 0.045),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: tokens.glassBorder),
            ),
            child: Row(
              children: [
                Text(phone.cart[i].emoji, style: const TextStyle(fontSize: 24)),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        phone.cart[i].title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.6,
                          fontWeight: FontWeight.w800,
                          color: tokens.primaryText,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${phone.cart[i].price}  ${phone.cart[i].note}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.2,
                          color: tokens.secondaryText,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton(
                  key: Key('phone_mention_cart_$i'),
                  style: TextButton.styleFrom(
                    foregroundColor: accent,
                    padding: const EdgeInsets.symmetric(horizontal: 7),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  onPressed: () => _triggerMention(
                    '*笑着戳了戳${widget.characterName}的手背，眼神狡黠* 「听说某人的购物车里悄悄躺着「${phone.cart[i].title}」？不如我来买单吧。」',
                  ),
                  child: const Text(
                    '提起',
                    style: TextStyle(fontSize: 11.8, fontWeight: FontWeight.w800),
                  ),
                ),
              ],
            ),
          ),
          if (i != phone.cart.length - 1) const SizedBox(height: 8),
        ],
      ],
    );
  }
}

class _PhoneDockItem extends StatelessWidget {
  const _PhoneDockItem({
    super.key,
    required this.emoji,
    required this.label,
    required this.selected,
    required this.accent,
    required this.onTap,
    this.badgeCount = 0,
  });

  final String emoji;
  final String label;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;
  final int badgeCount;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    return InkWell(
      borderRadius: BorderRadius.circular(14),
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? accent.withValues(alpha: tokens.isDark ? 0.24 : 0.14)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Text(emoji, style: const TextStyle(fontSize: 18)),
                if (badgeCount > 0)
                  Positioned(
                    right: -7,
                    top: -4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4.5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFEF4444),
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        '$badgeCount',
                        style: const TextStyle(
                          fontSize: 9.2,
                          fontWeight: FontWeight.w800,
                          color: Colors.white,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: TextStyle(
                fontSize: 11,
                fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                color: selected ? accent : tokens.secondaryText,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════
// 3. 「🎭 AI 替身代写 (Impersonate)」玩家视角代写抽屉
// ═══════════════════════════════════════════════════════════════════

Future<void> showImpersonateComposerSheet(
  BuildContext context, {
  required String characterId,
  required String characterName,
  required Color accentColor,
  String recentContext = '',
  required ValueChanged<String> onFillInput,
  required ValueChanged<String> onSendDirectly,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _ImpersonateComposerSheet(
      characterId: characterId,
      characterName: characterName,
      accentColor: accentColor,
      recentContext: recentContext,
      onFillInput: onFillInput,
      onSendDirectly: onSendDirectly,
    ),
  );
}

class _ImpersonateComposerSheet extends StatefulWidget {
  const _ImpersonateComposerSheet({
    required this.characterId,
    required this.characterName,
    required this.accentColor,
    required this.recentContext,
    required this.onFillInput,
    required this.onSendDirectly,
  });

  final String characterId;
  final String characterName;
  final Color accentColor;
  final String recentContext;
  final ValueChanged<String> onFillInput;
  final ValueChanged<String> onSendDirectly;

  @override
  State<_ImpersonateComposerSheet> createState() =>
      _ImpersonateComposerSheetState();
}

class _ImpersonateComposerSheetState extends State<_ImpersonateComposerSheet> {
  String _style = 'warm';
  final TextEditingController _hintCtrl = TextEditingController();
  String _draftText = '';
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _draftText = TavernPlayExtrasApi.buildLocalFallbackImpersonate(
      characterName: widget.characterName,
      style: _style,
    );
    unawaited(_generate());
  }

  @override
  void dispose() {
    _hintCtrl.dispose();
    super.dispose();
  }

  Future<void> _generate() async {
    if (_loading) return;
    setState(() => _loading = true);
    final res = await TavernPlayExtrasApi.instance.fetchImpersonate(
      characterId: widget.characterId,
      characterName: widget.characterName,
      style: _style,
      recentContext: widget.recentContext,
      draftHint: _hintCtrl.text,
    );
    if (!mounted) return;
    setState(() {
      _draftText = res.content;
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final accent = widget.accentColor;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final screenH = MediaQuery.sizeOf(context).height;

    return SafeArea(
      top: false,
      child: Padding(
        padding: EdgeInsets.only(bottom: bottomInset),
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 580,
              maxHeight: screenH * 0.84,
            ),
            child: Container(
              key: const Key('impersonate_composer_sheet'),
              margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
              decoration: BoxDecoration(
                color: tokens.surfaceElevated.withValues(alpha: 0.98),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: accent.withValues(alpha: 0.42),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Material(
                type: MaterialType.transparency,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 13, 10, 9),
                      child: Row(
                        children: [
                          const Text('🎭', style: TextStyle(fontSize: 20)),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'AI 替身代写（玩家视角）',
                                  style: TextStyle(
                                    fontSize: 15.5,
                                    fontWeight: FontWeight.w800,
                                    color: tokens.primaryText,
                                  ),
                                ),
                                Text(
                                  '卡壳时替你代写一段细腻接戏台词，微调后再发送',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11.6,
                                    color: tokens.secondaryText,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          IconButton(
                            onPressed: () => Navigator.of(context).pop(),
                            icon: Icon(
                              Icons.close_rounded,
                              color: tokens.secondaryText,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Divider(height: 1, color: tokens.glassBorder),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Wrap(
                              spacing: 7,
                              runSpacing: 7,
                              children: [
                                for (final item in const [
                                  ('warm', '🌸 温柔共情'),
                                  ('bold', '⚡ 直球推进'),
                                  ('playful', '✨ 反差整活'),
                                  ('literary', '🎬 电影文学'),
                                ])
                                  ChoiceChip(
                                    key: Key('impersonate_style_${item.$1}'),
                                    selected: _style == item.$1,
                                    selectedColor:
                                        accent.withValues(alpha: 0.22),
                                    label: Text(
                                      item.$2,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    visualDensity: VisualDensity.compact,
                                    onSelected: (_) {
                                      setState(() => _style = item.$1);
                                      unawaited(_generate());
                                    },
                                  ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    key: const Key('impersonate_hint_input'),
                                    controller: _hintCtrl,
                                    style: TextStyle(
                                      fontSize: 12.8,
                                      color: tokens.primaryText,
                                    ),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      hintText: '可选：写一句思路关键词（如：假装吃醋、递外套）…',
                                      hintStyle: TextStyle(
                                        fontSize: 12,
                                        color: tokens.secondaryText,
                                      ),
                                      filled: true,
                                      fillColor: tokens.primaryText
                                          .withValues(alpha: 0.05),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(12),
                                        borderSide: BorderSide(
                                          color: tokens.glassBorder,
                                        ),
                                      ),
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(12),
                                        borderSide: BorderSide(
                                          color: tokens.glassBorder,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                FilledButton.tonalIcon(
                                  key: const Key('impersonate_regen_btn'),
                                  onPressed: _loading ? null : _generate,
                                  icon: _loading
                                      ? SizedBox(
                                          width: 13,
                                          height: 13,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                            color: accent,
                                          ),
                                        )
                                      : const Icon(
                                          Icons.auto_awesome_rounded,
                                          size: 16,
                                        ),
                                  label: Text(_loading ? '构思中' : '换一版'),
                                ),
                              ],
                            ),
                            const SizedBox(height: 12),
                            Container(
                              key: const Key('impersonate_preview_box'),
                              padding: const EdgeInsets.all(13),
                              decoration: BoxDecoration(
                                color: accent.withValues(
                                  alpha: tokens.isDark ? 0.13 : 0.07,
                                ),
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: accent.withValues(alpha: 0.34),
                                ),
                              ),
                              child: Text(
                                _draftText,
                                style: TextStyle(
                                  fontSize: 13.4,
                                  height: 1.6,
                                  color: tokens.primaryText,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Divider(height: 1, color: tokens.glassBorder),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                      child: Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              key: const Key('impersonate_fill_btn'),
                              onPressed: _draftText.trim().isEmpty
                                  ? null
                                  : () {
                                      final text = _draftText.trim();
                                      Navigator.of(context).pop();
                                      widget.onFillInput(text);
                                    },
                              icon: const Icon(Icons.edit_note_rounded, size: 17),
                              label: const Text('填入微调'),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: FilledButton.icon(
                              key: const Key('impersonate_send_btn'),
                              style: FilledButton.styleFrom(
                                backgroundColor: accent,
                                foregroundColor: Colors.white,
                              ),
                              onPressed: _draftText.trim().isEmpty
                                  ? null
                                  : () {
                                      final text = _draftText.trim();
                                      Navigator.of(context).pop();
                                      widget.onSendDirectly(text);
                                    },
                              icon: const Icon(Icons.send_rounded, size: 16),
                              label: const Text('直接发送'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
