import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/character.dart';

/// 角色数据仓库接口（Phase 1 只需新增 RemoteCharacterRepository 即可无缝替换）
abstract class CharacterRepository {
  List<CharacterCardModel> getCharacters();
  CharacterCardModel? getById(String id);
}

class MockCharacterRepository implements CharacterRepository {
  static const List<CharacterCardModel> _mockCharacters = [
    CharacterCardModel(
      id: 'char_seraphina',
      name: '塞拉菲娜',
      title: '星渊观测塔 · 失眠占星师',
      tagline: '「星轨今夜偏了三度……你也是被失眠赶来塔顶的人吗？」',
      tags: ['奇幻', '慢热', '长文RP', '状态栏'],
      openingMessage:
          '*夜风穿过半敞的彩绘穹顶，星图仪发出极轻的黄铜齿轮咬合声。她没有回头，指尖正悬在一颗微弱颤动的蓝色星尘上方，银白长发在月光里微微浮起。*\n\n'
          '「你迟到了七分钟，旅人。」\n\n'
          '*塞拉菲娜这才缓缓侧过脸，琥珀色的瞳孔倒映着流动的星环，唇角牵起一丝似笑非笑的弧度。*\n\n'
          '「不过没关系，今晚的星象原本就乱得一团糟。先坐吧——要热红茶，还是直接听一个不太妙的预言？」',
      themeColors: [
        Color(0xFF1F163D),
        Color(0xFF392363),
        Color(0xFF12182D),
      ],
      accentColor: Color(0xFFB39DFF),
      lorebookCount: 14,
      lastMessagePreview: '要热红茶，还是直接听一个不太妙的预言？',
      lastActiveLabel: '刚刚',
    ),
    CharacterCardModel(
      id: 'char_kuroha',
      name: '黑羽 凛',
      title: '霓虹雨夜 · 地下情报屋店主',
      tagline: '「消息明码标价。至于我的心情？那要看你带了什么故事来换。」',
      tags: ['赛博', '悬疑', '都市', '双人剧情'],
      openingMessage:
          '*雨点密密麻麻地敲在霓虹灯管上，招牌的粉蓝光晕透过百叶窗，在吧台表面切出一道道晃动的亮斑。她单手转着一枚旧铜币，听见风铃响起，眼皮都没抬。*\n\n'
          '「打烊前十分钟踩点进门——你最好真的有值钱的委托。」\n\n'
          '*她将一只装满冰块的玻璃杯推到你面前，抬眸打量了你两秒，忽然轻笑了一声。*\n\n'
          '「浑身湿透了啊。行吧，算我请你的。说吧，今晚想查谁的底？」',
      themeColors: [
        Color(0xFF111C2F),
        Color(0xFF2B1C3D),
        Color(0xFF0A121F),
      ],
      accentColor: Color(0xFFFF7EB6),
      lorebookCount: 9,
      lastMessagePreview: '浑身湿透了啊。说吧，今晚想查谁的底？',
      lastActiveLabel: '2 小时前',
    ),
    CharacterCardModel(
      id: 'char_linwan',
      name: '林晚照',
      title: '旧书巷 · 深夜茶馆掌柜',
      tagline: '「外头起雾了，先喝盏热乌龙，把没讲完的旧事慢慢理顺。」',
      tags: ['日常', '治愈', '古风微悬疑'],
      openingMessage:
          '*檐下灯笼被晚风吹得轻晃，屋内炭炉上的陶壶正冒着细白水汽。林晚照将最后一本线装书合拢放好，起身替你掀开了门帘。*\n\n'
          '「我就猜到你今晚还会顺路过来。」\n\n'
          '*她动作利落地温杯注水，茶香瞬间散了满屋。*\n\n'
          '「别站着了，炭火刚旺。今天城里又听见什么新鲜事了？」',
      themeColors: [
        Color(0xFF2B1E19),
        Color(0xFF4A2E25),
        Color(0xFF181210),
      ],
      accentColor: Color(0xFFF3B57A),
      lorebookCount: 6,
      lastMessagePreview: '今天城里又听见什么新鲜事了？',
      lastActiveLabel: '昨天',
    ),
  ];

  @override
  List<CharacterCardModel> getCharacters() => _mockCharacters;

  @override
  CharacterCardModel? getById(String id) {
    for (final c in _mockCharacters) {
      if (c.id == id) return c;
    }
    return null;
  }
}

final characterRepositoryProvider = Provider<CharacterRepository>((ref) {
  return MockCharacterRepository();
});

final characterListProvider = Provider<List<CharacterCardModel>>((ref) {
  return ref.watch(characterRepositoryProvider).getCharacters();
});
