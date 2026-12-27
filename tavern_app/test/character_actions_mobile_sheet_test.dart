import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/data/mock_character_repository.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/characters/presentation/character_shelf_screen.dart';

class _TestCustomCharacterListNotifier extends CharacterListNotifier {
  _TestCustomCharacterListNotifier(this._items);

  final List<CharacterCardModel> _items;

  @override
  List<CharacterCardModel> build() => _items;
}

const _sampleCustomCard = CharacterCardModel(
  id: 'custom_wenruyu_mobile',
  name: '温如玉',
  title: '温婉古书店姐姐',
  tagline: '雨夜旧书店的昏黄灯光下等你推门而入',
  tags: ['古书店', '治愈', '长文RP'],
  openingMessage: '欢迎来到拾光古书店。',
  themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
  accentColor: Color(0xFFFB7299),
  lorebookCount: 3,
  lastMessagePreview: '欢迎来到拾光古书店。',
  lastActiveLabel: '刚刚',
  isCustom: true,
  portraitAssetOrUrl: 'assets/portraits/seraphina.jpg',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('手机端长按人物卡操作抽屉适配回归测试', () {
    testWidgets(
      '360x640 小屏 + 48px 安卓底栏 + 1.2x 字体缩放下，长按自建角色卡后「删除角色书」完整可见不被遮挡且可直接点击',
      (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1.0;
        tester.view.viewPadding = const FakeViewPadding(top: 28, bottom: 48);
        tester.view.padding = const FakeViewPadding(top: 28, bottom: 48);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewPadding);
        addTearDown(tester.view.resetPadding);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              characterListProvider.overrideWith(
                () => _TestCustomCharacterListNotifier(
                  const [_sampleCustomCard],
                ),
              ),
            ],
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.values.first),
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: const TextScaler.linear(1.2),
                ),
                child: child!,
              ),
              home: const CharacterShelfScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 触发人物卡长按菜单
        final cardFinder = find.text('温如玉').first;
        expect(cardFinder, findsOneWidget);
        await tester.longPress(cardFinder);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('character_actions_sheet')), findsOneWidget);
        expect(
          find.byKey(const Key('character_actions_scroll_view')),
          findsOneWidget,
        );

        final deleteBtn = find.byKey(const Key('character_action_delete_btn'));
        expect(deleteBtn, findsOneWidget);
        expect(find.text('删除角色书'), findsOneWidget);

        // 确认删除按钮完全位于可视屏内且在 48px 手机系统底部导航栏之上
        final deleteRect = tester.getRect(deleteBtn);
        expect(deleteRect.top, greaterThanOrEqualTo(28.0));
        expect(deleteRect.bottom, lessThanOrEqualTo(640.0 - 48.0));
        expect(tester.takeException(), isNull);

        // 直接点击底部删除按钮，确认弹出删除确认框且零异常
        await tester.tap(deleteBtn);
        await tester.pumpAndSettle();
        expect(find.text('确定要从书架删除「温如玉」吗？'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '超矮横屏/分屏（360x500）下，中间功能项可顺滑滚动且底部删除键始终常驻可点击无溢出',
      (tester) async {
        tester.view.physicalSize = const Size(360, 500);
        tester.view.devicePixelRatio = 1.0;
        tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 34);
        tester.view.padding = const FakeViewPadding(top: 24, bottom: 34);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetViewPadding);
        addTearDown(tester.view.resetPadding);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              characterListProvider.overrideWith(
                () => _TestCustomCharacterListNotifier(
                  const [_sampleCustomCard],
                ),
              ),
            ],
            child: MaterialApp(
              theme: buildTavernTheme(TavernThemePreset.values.first),
              home: const CharacterShelfScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        final cardText = find.text('温如玉').first;
        await tester.ensureVisible(cardText);
        await tester.pumpAndSettle();
        await tester.longPress(cardText);
        await tester.pumpAndSettle();

        final scrollView = find.byKey(const Key('character_actions_scroll_view'));
        final deleteBtn = find.byKey(const Key('character_action_delete_btn'));
        expect(scrollView, findsOneWidget);
        expect(deleteBtn, findsOneWidget);
        expect(tester.takeException(), isNull);

        // 中间菜单可向上滚动以访问导出选项，同时删除键仍停留在安全区上方
        await tester.drag(scrollView, const Offset(0, -240));
        await tester.pumpAndSettle();
        expect(find.text('导出 PNG 角色卡'), findsOneWidget);

        final deleteRect = tester.getRect(deleteBtn);
        expect(deleteRect.bottom, lessThanOrEqualTo(500.0 - 34.0));
        expect(tester.takeException(), isNull);
      },
    );
  });
}
