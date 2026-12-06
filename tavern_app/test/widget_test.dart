import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/main.dart';

void main() {
  testWidgets('QQ式左上角头像侧边抽屉与背景立绘书架全链路测试', (WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: TavernApp(),
      ),
    );
    await tester.pumpAndSettle();

    // 1. 登录页通过游客进入首页
    await tester.ensureVisible(find.text('游客免登录抢先体验'));
    await tester.tap(find.text('游客免登录抢先体验'));
    await tester.pumpAndSettle();

    // 2. 首页左上角显示昵称与在线状态，且首页不再直接放“创建酒馆”悬浮按钮
    expect(find.text('旅人'), findsOneWidget);
    expect(find.text('在线 · 墨屿酒馆'), findsOneWidget);
    expect(find.text('塞拉菲娜'), findsOneWidget);
    expect(find.text('创建专属酒馆'), findsNothing);

    // 3. 点击左上角头像弹出 QQ 风格侧边栏，校验各项功能入口齐全
    await tester.tap(find.byKey(const Key('open_left_drawer_avatar')));
    await tester.pumpAndSettle();

    expect(find.text('切换账号'), findsOneWidget);
    expect(find.text('创建专属酒馆'), findsOneWidget);
    expect(find.text('导入角色卡'), findsOneWidget);
    expect(find.text('旅人人设名片'), findsOneWidget);
    expect(find.text('修改登录密码'), findsOneWidget);
    expect(find.text('外观与全局设置'), findsOneWidget);

    // 4. 从侧边栏点击「创建专属酒馆」进入创建页并新建角色
    await tester.tap(find.text('创建专属酒馆'));
    await tester.pumpAndSettle();

    expect(find.text('实时海报预览'), findsOneWidget);

    final nameField = find.byKey(const Key('create_tavern_name_field'));
    await tester.scrollUntilVisible(
      nameField,
      180,
      scrollable: find
          .descendant(
            of: find.byType(ListView).first,
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.enterText(
      find.descendant(of: nameField, matching: find.byType(TextField)),
      '白川 零',
    );
    await tester.pump();

    await tester.tap(find.text('点亮招牌并进入酒馆'));
    await tester.pumpAndSettle();

    expect(find.text('白川 零'), findsWidgets);
  });
}
