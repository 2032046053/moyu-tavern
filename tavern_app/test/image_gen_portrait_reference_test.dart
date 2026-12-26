import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:tavern_app/core/theme/tavern_theme.dart';
import 'package:tavern_app/features/characters/domain/character.dart';
import 'package:tavern_app/features/characters/domain/portrait_media.dart';
import 'package:tavern_app/features/image_gen/presentation/image_gen_controller.dart';
import 'package:tavern_app/features/image_gen/presentation/image_gen_studio_widgets.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('剧情生图实时参考当前立绘回归测试', () {
    test('resolvePosterOrImageUrl 更换静态/动态图片立绘后优先返回新图而非残留旧 posterUrl', () {
      const meta = PortraitMediaMeta(
        mediaUrl: '/uploads/portraits/new_portrait.png',
        posterUrl: '/uploads/portraits/old_poster.png',
      );
      final resolved = meta.resolvePosterOrImageUrl(
        '/uploads/portraits/new_portrait.png',
        PortraitMediaType.image,
      );
      expect(resolved, endsWith('/uploads/portraits/new_portrait.png'));

      // 视频立绘仍正确回退至静态封面 posterUrl
      const videoMeta = PortraitMediaMeta(
        mediaUrl: '/uploads/portraits/loop.mp4',
        posterUrl: '/uploads/portraits/video_poster.jpg',
      );
      final videoResolved = videoMeta.resolvePosterOrImageUrl(
        '/uploads/portraits/loop.mp4',
        PortraitMediaType.video,
      );
      expect(videoResolved, endsWith('/uploads/portraits/video_poster.jpg'));
    });

    test('resolveActivePortraitReferenceUrl 区分自定义角色新立绘与官方角色自定义立绘覆盖', () {
      const customChar = CharacterCardModel(
        id: 'c_custom_1',
        name: '林晚',
        title: '测试卡',
        tagline: '测试',
        tags: ['测试'],
        openingMessage: '',
        themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
        accentColor: Color(0xFFFB7299),
        lorebookCount: 0,
        lastMessagePreview: '',
        lastActiveLabel: '',
        isCustom: true,
        portraitAssetOrUrl: '/uploads/portraits/updated_custom_portrait.png',
        portraitType: PortraitMediaType.image,
        portraitMeta: PortraitMediaMeta(
          mediaUrl: '/uploads/portraits/updated_custom_portrait.png',
        ),
      );
      expect(
        resolveActivePortraitReferenceUrl(
          customChar,
          perCharacterBackgroundUrl: '/uploads/bg_room.jpg',
        ),
        endsWith('/uploads/portraits/updated_custom_portrait.png'),
      );

      // 官方角色通过「换动态立绘」保存在 chatBackgroundByCharacter，应优先作为生图参考立绘
      const officialChar = CharacterCardModel(
        id: 'c_official_1',
        name: '星语',
        title: '官方角色',
        tagline: '测试',
        tags: ['官方'],
        openingMessage: '',
        themeColors: [Color(0xFF1F163D), Color(0xFF392363)],
        accentColor: Color(0xFFFB7299),
        lorebookCount: 2,
        lastMessagePreview: '',
        lastActiveLabel: '',
        isCustom: false,
        portraitAssetOrUrl: 'assets/portraits/seraphina.jpg',
      );
      expect(
        resolveActivePortraitReferenceUrl(
          officialChar,
          perCharacterBackgroundUrl: '/uploads/portraits/official_override.webp',
        ),
        endsWith('/uploads/portraits/official_override.webp'),
      );

      // 若官方角色换成了循环 MP4 背景，自动提取其中的 posterUrl 作为参考图
      expect(
        resolveActivePortraitReferenceUrl(
          officialChar,
          perCharacterBackgroundUrl: '/uploads/portraits/custom_loop.mp4',
          perCharacterBackgroundMeta: const {
            'posterUrl': '/uploads/portraits/custom_loop_poster.png',
          },
        ),
        endsWith('/uploads/portraits/custom_loop_poster.png'),
      );
    });

    testWidgets('剧情生图创作窗展示当前参考立绘实时预览卡片并支持开关与切换（360px 零溢出）',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: buildTavernTheme(TavernThemePreset.values.first),
            home: Builder(
              builder: (ctx) => Scaffold(
                body: Center(
                  child: ElevatedButton(
                    onPressed: () => showStoryIllustrationComposerSheet(
                      ctx,
                      chatId: '',
                      messageId: 'm_1',
                      characterId: 'c_custom_1',
                      characterName: '星野奏',
                      accentColor: const Color(0xFFFB7299),
                      sceneText: '她在夜色下回眸一笑。',
                      initialPrompt: 'existing prompt',
                      referencePortraitUrl:
                          'assets/portraits/seraphina.jpg',
                      alternateBackgroundUrl:
                          'assets/portraits/kuroha.jpg',
                      onIllustrationGenerated: (_) {},
                    ),
                    child: const Text('打开生图窗'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('打开生图窗'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('composer_reference_portrait_card')),
          findsOneWidget);
      expect(find.text('当前生图参考立绘（已实时同步）'), findsOneWidget);
      expect(find.text('改用自定义背景图参考'), findsOneWidget);

      await tester.tap(find.text('改用自定义背景图参考'));
      await tester.pumpAndSettle();
      expect(find.text('当前参考图：自定义剧场背景'), findsOneWidget);

      await tester.tap(find.byKey(const Key('composer_use_portrait_ref_switch')));
      await tester.pumpAndSettle();
      expect(find.text('已关闭立绘参考（仅按文本描述绘制）'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    test('formatImagePromptSourceLabel 正确格式化各类写词来源标识', () {
      expect(
        formatImagePromptSourceLabel('llm_vision:gemini-2.5-pro'),
        'AI 视觉写词 (gemini-2.5-pro)',
      );
      expect(
        formatImagePromptSourceLabel('llm_cinematic:gemini-2.5-pro'),
        'AI 意境写词 (gemini-2.5-pro)',
      );
      expect(
        formatImagePromptSourceLabel('llm:deepseek-chat'),
        'AI 剧情写词 (deepseek-chat)',
      );
      expect(formatImagePromptSourceLabel('inline_tag'), '正文随文标签');
      expect(formatImagePromptSourceLabel('fallback'), '离线场景提取');
      expect(formatImagePromptSourceLabel('manual'), '手动编辑词');
    });
  });
}
