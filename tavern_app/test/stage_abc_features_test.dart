import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tavern_app/core/platform/desktop_workspace_prefs.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/characters/domain/character_card_exporter.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/domain/chat_novel_exporter.dart';
import 'package:tavern_app/features/chat/presentation/widgets/chat_rp_tools_sheets.dart';
import 'package:tavern_app/shared/widgets/site_broadcast_overlay.dart';

Uint8List _buildMinimalPngBytes() {
  // 合法最小 1x1 PNG（IHDR + IDAT + IEND）
  return Uint8List.fromList(const <int>[
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
    0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
    0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53,
    0xDE,
    0x00, 0x00, 0x00, 0x0C, 0x49, 0x44, 0x41, 0x54,
    0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, 0x00,
    0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0,
    0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44,
    0xAE, 0x42, 0x60, 0x82,
  ]);
}

void main() {
  group('阶段 A/B/C 核心功能回归测试', () {
    test('阶段A：全站公告与维护模式模型解析正确', () {
      final ann = SiteAnnouncement.fromJson(const {
        'active': true,
        'id': 'ann_2026',
        'title': '周末双倍上新',
        'content': '新立绘已上线',
        'level': 'promo',
        'displayMode': 'both',
      });
      expect(ann.active, isTrue);
      expect(ann.id, 'ann_2026');
      expect(ann.displayMode, 'both');

      final maint = SiteMaintenanceInfo.fromJson(const {
        'maintenance': true,
        'title': '酒馆修缮中',
        'detail': '预计 10 分钟后开放',
        'eta': '22:00',
      });
      expect(maint.enabled, isTrue);
      expect(maint.title, '酒馆修缮中');
      expect(maint.message, '预计 10 分钟后开放');
      expect(maint.eta, '22:00');
    });

    test('阶段B：桌面端托盘与全局老板键偏好序列化往返一致', () {
      const prefs = DesktopWorkspacePrefs(
        closeToTray: true,
        bossKeyEnabled: true,
        bossKeyCombo: 'ctrl+shift+h',
      );
      final restored = DesktopWorkspacePrefs.fromJson(prefs.toJson());
      expect(restored.closeToTray, isTrue);
      expect(restored.bossKeyEnabled, isTrue);
      expect(restored.bossKeyCombo, 'ctrl+shift+h');
    });

    test('阶段C：轻小说导出器清洗思维链/状态栏并生成 HTML / MD / TXT', () {
      final messages = <ChatMessage>[
        ChatMessage(
          id: 'm1',
          role: MessageRole.assistant,
          branches: const [
            '<thinking>隐藏思考内容</thinking>\n*星风吹拂*\n「欢迎来到酒馆」\n<status>地点: 塔顶 | 好感: 80</status>',
          ],
          createdAt: DateTime(2026, 12, 14),
        ),
        ChatMessage(
          id: 'm2',
          role: MessageRole.user,
          branches: const ['「今晚月色真美」'],
          createdAt: DateTime(2026, 12, 14),
        ),
      ];

      final md = ChatNovelExporter.buildMarkdown(
        bookTitle: '星海夜话',
        characterName: '塞拉菲娜',
        userName: '旅人',
        messages: messages,
      );
      expect(md, contains('# 星海夜话'));
      expect(md, contains('欢迎来到酒馆'));
      expect(md, isNot(contains('隐藏思考内容')));
      expect(md, isNot(contains('地点: 塔顶')));

      final txt = ChatNovelExporter.buildPlainText(
        bookTitle: '星海夜话',
        characterName: '塞拉菲娜',
        userName: '旅人',
        messages: messages,
      );
      expect(txt, contains('《星海夜话》'));
      expect(txt, contains('今晚月色真美'));

      final html = ChatNovelExporter.buildStyledHtml(
        bookTitle: '星海夜话',
        characterName: '塞拉菲娜',
        userName: '旅人',
        messages: messages,
      );
      expect(html, contains('<!DOCTYPE html>'));
      expect(html, contains('class="dlg"'));
      expect(html, contains('切换 羊皮纸 / 深夜 护眼模式'));
    });

    test('阶段C：标准 SillyTavern V2 PNG 角色卡嵌入 chara 数据块无损往返', () {
      const card = CharacterCardModel(
        id: 'char_test',
        name: '雪见樱',
        title: '冬日温泉旅馆老板娘',
        tagline: '「外头下雪了，快进来烤烤火。」',
        tags: ['治愈', '温泉'],
        openingMessage: '欢迎光临雪见亭！',
        systemPersona: '温柔细心的温泉旅馆老板娘',
        themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
        accentColor: Color(0xFFFB7299),
        lorebookCount: 2,
        lastMessagePreview: '',
        lastActiveLabel: '刚刚',
      );
      final v2 = CharacterCardPngExporter.buildCardV2Json(card);
      final embedded = CharacterCardPngExporter.embedCharaChunkIntoPng(
        _buildMinimalPngBytes(),
        v2,
      );
      // 验证 PNG 头与 tEXt chara 数据块存在且能无损 Base64 解码回原角色名
      expect(embedded.sublist(0, 8),
          const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
      final rawLatin = latin1.decode(embedded);
      final marker = rawLatin.indexOf('tEXtchara\x00');
      expect(marker, greaterThan(0));
      final view = ByteData.sublistView(embedded);
      final chunkLen = view.getUint32(marker - 4, Endian.big);
      final payloadStart = marker + 'tEXtchara\x00'.length;
      final b64Len = chunkLen - 'chara\x00'.length;
      final b64Str =
          ascii.decode(embedded.sublist(payloadStart, payloadStart + b64Len));
      final decoded =
          jsonDecode(utf8.decode(base64Decode(b64Str))) as Map<String, dynamic>;
      expect(decoded['spec'], 'chara_card_v2');
      expect((decoded['data'] as Map<String, dynamic>)['name'], '雪见樱');
      expect((decoded['data'] as Map<String, dynamic>)['first_mes'], '欢迎光临雪见亭！');
    });

    test('阶段C：金句书签按角色本地持久化读写正确', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      expect(await ChatBookmarkStore.load('char_a'), isEmpty);
      await ChatBookmarkStore.save('char_a', {'msg_1', 'msg_5'});
      final loaded = await ChatBookmarkStore.load('char_a');
      expect(loaded, containsAll(<String>['msg_1', 'msg_5']));
      expect(await ChatBookmarkStore.load('char_b'), isEmpty);
    });
  });
}
