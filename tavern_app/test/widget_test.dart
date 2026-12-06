import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/main.dart';

void main() {
  testWidgets('登录页、书架与自定义创建酒馆全链路渲染测试', (WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: TavernApp(),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 默认进入登录/注册毛玻璃界面
    expect(find.text('账号登录'), findsOneWidget);
    expect(find.text('注册新旅人'), findsOneWidget);
    expect(find.text('游客免登录抢先体验'), findsOneWidget);

    // 2. 点击游客体验进入书架首页
    await tester.ensureVisible(find.text('游客免登录抢先体验'));
    await tester.tap(find.text('游客免登录抢先体验'));
    await tester.pumpAndSettle();

    expect(find.text('欢迎回来，旅人'), findsOneWidget);
    expect(find.text('塞拉菲娜'), findsOneWidget);
    expect(find.text('创建酒馆'), findsOneWidget);

    // 3. 进入创建专属酒馆工坊并创建角色
    await tester.tap(find.text('创建酒馆'));
    await tester.pumpAndSettle();

    expect(find.text('创建专属酒馆'), findsOneWidget);
    expect(find.text('实时海报预览'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '白川 零');
    await tester.pump();

    await tester.tap(find.text('点亮招牌并进入酒馆'));
    await tester.pumpAndSettle();

    // 4. 自动进入新建酒馆聊天页并校验输入框就绪
    expect(find.text('白川 零'), findsWidgets);
    expect(find.byType(TextField), findsOneWidget);
  });
}
