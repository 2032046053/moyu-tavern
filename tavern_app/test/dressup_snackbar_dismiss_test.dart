import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/settings/presentation/theme_garb_store_view.dart';

void main() {
  testWidgets('个性装扮工坊换装提示条支持撤销且 3.5 秒后自动消失', (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer();
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (ctx, ref, _) {
            final preset = ref.watch(uiPreferencesProvider).preset;
            return MaterialApp(
              theme: buildTavernTheme(preset),
              home: const Scaffold(body: ThemeGarbStoreView()),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    final initialPreset = container.read(uiPreferencesProvider).preset;
    final equipButtons = find.text('立即换装');
    expect(equipButtons, findsWidgets);

    // 1. 点击换装后弹出 SnackBar 与「撤销」按钮
    await tester.ensureVisible(equipButtons.first);
    await tester.tap(equipButtons.first);
    await tester.pumpAndSettle();

    expect(find.byType(SnackBar), findsOneWidget);
    expect(find.textContaining('已换上「'), findsOneWidget);
    expect(find.byKey(const Key('dressup_snackbar_undo_btn')), findsOneWidget);
    final equippedPreset = container.read(uiPreferencesProvider).preset;
    expect(equippedPreset, isNot(initialPreset));

    // 2. 等待超过 3.5 秒后应自动关闭（不再被 SnackBarAction 阻塞）
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsNothing);

    // 3. 再次换装并点击「撤销」，应恢复原主题并关闭提示条
    final nextEquipButtons = find.text('立即换装');
    await tester.ensureVisible(nextEquipButtons.first);
    await tester.tap(nextEquipButtons.first);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('dressup_snackbar_undo_btn')), findsOneWidget);
    await tester.tap(find.byKey(const Key('dressup_snackbar_undo_btn')));
    await tester.pumpAndSettle();

    expect(container.read(uiPreferencesProvider).preset, equals(equippedPreset));
    expect(find.byType(SnackBar), findsNothing);
  });
}
