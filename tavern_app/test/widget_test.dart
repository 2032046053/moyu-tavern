import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tavern_app/main.dart';

void main() {
  testWidgets('墨屿酒馆首页与聊天页核心渲染测试', (WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: TavernApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('墨屿酒馆'), findsOneWidget);
    expect(find.text('塞拉菲娜'), findsOneWidget);

    await tester.tap(find.text('塞拉菲娜'));
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);
  });
}
