import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/chat/domain/chat_message.dart';
import 'package:tavern_app/features/chat/presentation/chat_controller.dart';
import 'package:tavern_app/features/chat/presentation/widgets/session_control_drawer.dart';
import 'package:tavern_app/features/chat/presentation/widgets/status_bar_card.dart';
import 'package:tavern_app/features/plugins/domain/tavern_plugin.dart';
import 'package:tavern_app/features/plugins/presentation/widgets/floating_plugin_overlay.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('侧边栏好感度总开关与深度插件运行时桥接测试', () {
    testWidgets('StatusBarCard 关闭 showAffinity 时隐藏好感胶囊与进度条并保留地点心境',
        (tester) async {
      const sampleStatus = CharacterStatusData(
        timeText: '22:30 · 雨夜',
        location: '地下拍卖场',
        mood: '冷静审视',
        affinity: 68,
        innerThought: '“先观察全场动向。”',
      );

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: const Scaffold(
              body: Column(
                children: [
                  StatusBarCard(
                    key: Key('sb_on'),
                    status: sampleStatus,
                    accentColor: Color(0xFFFB7299),
                    blur: 10,
                    showAffinity: true,
                  ),
                  StatusBarCard(
                    key: Key('sb_off'),
                    status: sampleStatus,
                    accentColor: Color(0xFFFB7299),
                    blur: 10,
                    showAffinity: false,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 开启态显示好感胶囊，关闭态不显示
      expect(
        find.descendant(
          of: find.byKey(const Key('sb_on')),
          matching: find.byKey(const Key('status_bar_affinity_pill')),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('sb_off')),
          matching: find.byKey(const Key('status_bar_affinity_pill')),
        ),
        findsNothing,
      );

      // 展开关闭态卡片：保留心境与内心独白，隐藏好感度进度条
      await tester.tap(find.byKey(const Key('sb_off')));
      await tester.pumpAndSettle();
      expect(find.text('当前心境：冷静审视'), findsWidgets);
      expect(
        find.descendant(
          of: find.byKey(const Key('sb_off')),
          matching: find.byKey(const Key('status_bar_affinity_bar')),
        ),
        findsNothing,
      );
    });

    testWidgets('SessionControlDrawer 在 306px 右栏宽度零溢出并可启用/停用角色好感度系统',
        (tester) async {
      const testChar = CharacterCardModel(
        id: 'char_vtb_auction',
        name: 'VTB拍卖会',
        title: '世界观模拟器',
        tagline: '纯剧情模拟',
        tags: ['模拟器'],
        themeColors: [Color(0xFF1F163D), Color(0xFF12182D)],
        accentColor: Color(0xFFFB7299),
        systemPersona: '你负责主持拍卖会。',
        openingMessage: '拍卖会正式开始。',
        lastActiveLabel: '刚刚',
        lastMessagePreview: '拍卖会正式开始。',
        lorebookCount: 2,
        initialLocation: '拍卖大厅',
        initialAffinity: 60,
      );

      late WidgetRef capturedRef;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.starlightOracle),
            home: Scaffold(
              body: SizedBox(
                width: 306,
                height: 760,
                child: Consumer(
                  builder: (context, ref, _) {
                    capturedRef = ref;
                    return const SessionControlDrawer(
                      character: testChar,
                      embedded: true,
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final switchFinder = find.byKey(const Key('drawer_enable_affinity_switch'));
      await tester.scrollUntilVisible(
        switchFinder,
        240,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();

      expect(switchFinder, findsOneWidget);
      expect(
        capturedRef.read(chatSessionProvider(testChar.id)).enableAffinity,
        isTrue,
      );

      await tester.tap(switchFinder);
      await tester.pumpAndSettle();

      expect(
        capturedRef.read(chatSessionProvider(testChar.id)).enableAffinity,
        isFalse,
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('moyu_enable_affinity_${testChar.id}'), isFalse);
      expect(tester.takeException(), isNull);
    });

    test('PluginRequestOverrides 深度字段（sessionIdMode/assistantPrefill/antiTruncation/extraBody）往返无损',
        () {
      final ov = PluginRequestOverrides.fromJson({
        'respectTavernSettings': false,
        'thinkingMode': 'control',
        'reasoningEffort': 'high',
        'stream': true,
        'sessionIdMode': 'fixed',
        'assistantPrefill': '*夜风轻拂*',
        'antiTruncation': true,
        'extraBody': {'seed': 123, 'repetition_penalty': 1.05},
      });
      expect(ov.hasActiveOverrides, isTrue);
      expect(ov.sessionIdMode, 'fixed');
      expect(ov.assistantPrefill, '*夜风轻拂*');
      expect(ov.antiTruncation, isTrue);
      expect(ov.extraBody['seed'], 123);

      final rt = PluginRequestOverrides.fromJson(ov.toJson());
      expect(rt.sessionIdMode, 'fixed');
      expect(rt.assistantPrefill, '*夜风轻拂*');
      expect(rt.antiTruncation, isTrue);
      expect(rt.extraBody['repetition_penalty'], 1.05);
    });

    test('dispatchPluginSandboxSlashCommand 精准分发沙盒斜杠指令至聊天室动作', () {
      final events = <String>[];
      void run(String cmd, {bool generating = false}) {
        dispatchPluginSandboxSlashCommand(
          cmd,
          isGenerating: generating,
          onSend: (t) async {
            events.add('send:$t');
            return true;
          },
          onSetInput: (t) => events.add('input:$t'),
          onEcho: (t) => events.add('echo:$t'),
          onContinue: () => events.add('continue'),
          onStartNewChat: () => events.add('new'),
          onRegenerate: () => events.add('regen'),
        );
      }

      run('/send 你好世界');
      run('/send 排队文本', generating: true);
      run('/setinput 草稿内容');
      run('/echo 插件提示成功');
      run('/continue');
      run('/new');
      run('/trigger');
      run('/custom-cmd arg1');

      expect(events, [
        'send:你好世界',
        'input:排队文本',
        'input:草稿内容',
        'echo:插件提示成功',
        'continue',
        'new',
        'regen',
        'input:/custom-cmd arg1',
      ]);
    });
  });
}
