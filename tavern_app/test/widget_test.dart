import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/main.dart';

void main() {
  testWidgets('B站风多主题装扮、世界书库下载上架与语音发送全链路测试', (WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    // 模拟原生录音通道：开始录音成功，停止后不返回文件
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('icu.moyubooks.tavern/voice'),
      (MethodCall call) async {
        switch (call.method) {
          case 'startRecording':
            return true;
          default:
            return null;
        }
      },
    );

    await tester.pumpWidget(
      const ProviderScope(
        child: TavernApp(),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 游客进入首页，验证默认 B站风音律樱粉装扮编号与三栏底部导航
    await tester.ensureVisible(find.text('游客免登录抢先体验'));
    await tester.tap(find.text('游客免登录抢先体验'));
    await tester.pumpAndSettle();

    expect(find.text('CD.019001'), findsOneWidget);
    expect(find.text('酒馆'), findsOneWidget);
    expect(find.text('世界书库'), findsOneWidget);
    expect(find.text('装扮'), findsOneWidget);

    // 2. 切换至「装扮」中心，体验换装功能
    await tester.tap(find.text('装扮'));
    await tester.pumpAndSettle();

    expect(find.text('星海圣咏 · 晶蝶神谕装扮'), findsOneWidget);
    final garbScrollable = find.byType(Scrollable).first;
    await tester.drag(garbScrollable, const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(find.text('音律炫彩 · 樱粉潮流装扮'), findsOneWidget);
    await tester.drag(garbScrollable, const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(find.text('甜莓女仆 · 草莓执事装扮'), findsOneWidget);
    await tester.tap(find.text('立即换装').first);
    await tester.pumpAndSettle();

    // 3. 切换至「世界书库」，测试免费下载新书入库（自动解锁配套新角色）与馆长上架入口
    await tester.tap(find.text('世界书库'));
    await tester.pumpAndSettle();

    expect(find.text('音律联觉 · 地下乐队偶像企划书'), findsOneWidget);
    await tester.tap(find.text('免费下载').first);
    await tester.pumpAndSettle();

    expect(find.text('✓ 已入库'), findsOneWidget);
    // 等待 2 秒下载提示条自动收起，避免遮挡聊天页底部输入栏按钮
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();

    // 4. 回到「酒馆」书架，校验世界书配套角色「星野 奏」已加入书架，并进入聊天测试发送语音
    await tester.tap(find.text('酒馆'));
    await tester.pumpAndSettle();

    expect(find.text('星野 奏'), findsOneWidget);
    await tester.tap(find.text('星野 奏'));
    await tester.pumpAndSettle();

    // 切换为语音模式 -> 点击开始录音 -> 点击发送语音
    await tester.tap(find.byKey(const Key('toggle_voice_input_mode')));
    await tester.pumpAndSettle();

    expect(find.text('按住说话 / 点击录音'), findsOneWidget);
    await tester.tap(find.byKey(const Key('hold_to_talk_button')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('发送语音'), findsOneWidget);
    await tester.tap(find.text('发送语音'));
    await tester.pump();

    // 等待模拟流式回复完成，确保无悬空 Timer
    await tester.pump(const Duration(seconds: 6));
    await tester.pumpAndSettle();

    expect(find.text('1"'), findsOneWidget);
  });
}
