import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../domain/chat_message.dart';

/// 聊天流式响应片段
class MockStreamResult {
  const MockStreamResult({
    required this.stream,
    required this.finalStatus,
  });

  final Stream<String> stream;
  final CharacterStatusData finalStatus;
}

/// 聊天数据仓库接口（Phase 1 接入 FastAPI SSE 时直接实现此接口）
abstract class ChatRepository {
  MockStreamResult streamReply({
    required String characterId,
    required String userInput,
    required int variantSeed,
  });
}

class MockChatRepository implements ChatRepository {
  static const List<String> _replyTemplates = [
    '*她微微偏过头，窗外的微光顺着睫毛落下一小片阴影。安静了几秒后，她轻轻把茶杯往你手边推近了一寸。*\n\n'
        '「说起来，我原本以为你会换一种更谨慎的问法。」\n\n'
        '*空气里浮着一点淡淡的柑橘与旧纸香气，她指尖在桌沿轻点两下，似乎正在权衡该把多少真相交给你。*\n\n'
        '「既然你都开口了，那我就先告诉你一半吧——剩下的一半，得看你今晚愿不愿意陪我走到天亮。」',
    '*听见你的话，她先是愣了半拍，随即发出一声极轻的叹息，像是终于松开了某种绷紧已久的防备。*\n\n'
        '「……真是拿你没办法。」\n\n'
        '*她转身从木架最上层取下一卷封着火漆的羊皮纸，递到你眼前时，指尖不经意擦过你的手背，带着一点微凉的温度。*\n\n'
        '「看仔细了。这里面记着的，可不是外头酒馆里随便能打听到的版本。」',
    '*她没有立刻回答，而是慢条斯理地拂平袖口褶皱，目光像审视一件稀奇藏品般在你脸上停了片刻。*\n\n'
        '「胆子比我想象中大一点嘛。」\n\n'
        '*远处的钟楼恰好敲响整点，低沉的余音在穹顶下回荡。她站起身，冲你微微抬了抬下巴。*\n\n'
        '「走吧，光靠嘴说太无趣了。我带你去个安静的地方，顺便验证一下你的直觉准不准。」',
  ];

  static const List<CharacterStatusData> _statusPresets = [
    CharacterStatusData(
      timeText: '23:18 · 微雨',
      location: '星渊观测塔 · 顶层露台',
      mood: '若有所思 · 带着试探',
      affinity: 68,
      innerThought: '“对方比预想中更敏锐……也许可以多透露一点星轨的秘密。”',
    ),
    CharacterStatusData(
      timeText: '23:24 · 雾散',
      location: '观测塔内室 · 书案旁',
      mood: '放松 · 微微动容',
      affinity: 74,
      innerThought: '“居然真的认真听完了。好久没遇到这么有耐心的人了。”',
    ),
    CharacterStatusData(
      timeText: '00:02 · 午夜',
      location: '螺旋阶梯 · 暗廊入口',
      mood: '兴致高涨 · 略带俏皮',
      affinity: 79,
      innerThought: '“希望待会儿看到真正的星图时，他还能保持现在这份镇定。”',
    ),
  ];

  @override
  MockStreamResult streamReply({
    required String characterId,
    required String userInput,
    required int variantSeed,
  }) {
    final text = _replyTemplates[variantSeed % _replyTemplates.length];
    final status = _statusPresets[variantSeed % _statusPresets.length];

    // 模拟真实 SSE 按词块流式吐字（每 35ms 吐出 2~4 个字符）
    Stream<String> generate() async* {
      final runes = text.runes.toList();
      const chunkSize = 3;
      for (var i = 0; i < runes.length; i += chunkSize) {
        final end = (i + chunkSize < runes.length) ? i + chunkSize : runes.length;
        await Future<void>.delayed(const Duration(milliseconds: 32));
        yield String.fromCharCodes(runes.sublist(i, end));
      }
    }

    return MockStreamResult(
      stream: generate(),
      finalStatus: status,
    );
  }
}

final chatRepositoryProvider = Provider<ChatRepository>((ref) {
  return MockChatRepository();
});
