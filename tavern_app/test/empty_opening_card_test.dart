import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/features/chat/data/mock_chat_repository.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('无开场白的场景卡初始化与开启新聊天均保持 0 条消息，绝不捏造默认酒馆迎宾句', () async {
    final ctrl = ChatSessionController(
      characterId: 'char_vtb_auction',
      characterName: 'VTB拍卖会',
      userName: 'sssss',
      enableStatusBar: true,
      chatRepository: MockChatRepository(),
      openingMessage: '',
      alternateGreetings: const <String>[],
      initialLocation: '拍卖会场',
      initialAffinity: 60,
      downloadedBooks: const [],
      signedIn: false,
    );
    addTearDown(ctrl.dispose);

    expect(ctrl.state.messages, isEmpty);

    final ok = await ctrl.startNewChat(title: '重开', archiveCurrent: false);
    expect(ok, isTrue);
    expect(ctrl.state.messages, isEmpty);
    expect(ctrl.state.totalMessages, 0);
  });

  test('存在真实开场白的角色卡正常渲染首楼消息并展开 {{user}} 宏', () {
    final ctrl = ChatSessionController(
      characterId: 'char_real_open',
      characterName: '星野奏',
      userName: 'sssss',
      enableStatusBar: false,
      chatRepository: MockChatRepository(),
      openingMessage: '拍卖师敲响木槌，望向 {{user}}。',
      alternateGreetings: const <String>[],
      initialLocation: '舞台',
      initialAffinity: 60,
      downloadedBooks: const [],
      signedIn: false,
    );
    addTearDown(ctrl.dispose);

    expect(ctrl.state.messages.length, 1);
    expect(ctrl.state.messages.first.content, '拍卖师敲响木槌，望向 sssss。');
  });
}
