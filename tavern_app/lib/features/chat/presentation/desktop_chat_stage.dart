import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../auth/presentation/auth_controller.dart';
import '../../characters/data/mock_character_repository.dart';
import '../../characters/domain/character.dart';
import '../../characters/domain/portrait_media.dart';
import '../../characters/presentation/widgets/portrait_import_sheet.dart';
import '../../settings/presentation/custom_background_sheet.dart';
import '../../settings/presentation/model_switcher_sheet.dart';
import '../domain/chat_message.dart';
import 'chat_controller.dart';
import 'widgets/chat_input_bar.dart';
import 'widgets/message_item.dart';
import 'widgets/session_control_drawer.dart';

/// 墨屿酒馆 · 电脑桌面端三栏 Galgame 剧场聊天室（宽度 >= 960 自动启用）
/// - 左翼：无消息遮挡的角色动态/Live2D/2.5D微呼吸专属立绘舞台 + 实时好感度/地点/心境状态浮岛（可一键折叠）
/// - 中枢：黄金阅读宽度（<= 820px）通透毛玻璃剧情舞台 + 底部宽幅创作输入台
/// - 右翼：常驻可折叠的会话、世界书、记忆、预设与外观实时控制台（100% 复用 SessionControlDrawer）
class DesktopChatStage extends ConsumerStatefulWidget {
  const DesktopChatStage({
    super.key,
    required this.character,
    required this.live2dController,
  });

  final CharacterCardModel character;
  final TavernLive2dController live2dController;

  @override
  ConsumerState<DesktopChatStage> createState() => _DesktopChatStageState();
}

class _DesktopChatStageState extends ConsumerState<DesktopChatStage> {
  bool _showPortraitWing = true;
  bool? _manualInspectorOpen; // null 表示超宽屏自动展开、标准宽屏默认折叠，手动点击后按用户偏好锁定

  CharacterStatusData? _findLatestStatus(List<ChatMessage> messages) {
    for (var i = messages.length - 1; i >= 0; i--) {
      final st = messages[i].statusData;
      if (st != null) return st;
    }
    return null;
  }

  Future<void> _handleImportDynamicPortrait(CharacterCardModel activeChar) async {
    if (activeChar.isCustom) {
      final imported = await showPortraitImportSheet(
        context,
        initialUrl: activeChar.portraitAssetOrUrl,
        initialType: activeChar.effectivePortraitType,
        initialMeta: activeChar.portraitMeta,
        title: '为「${activeChar.name}」导入动态立绘 / Live2D',
      );
      if (imported == null || !mounted) return;
      try {
        await ref.read(characterListProvider.notifier).updateCharacterPortrait(
              activeChar.id,
              portraitUrl: imported.portraitUrl,
              portraitType: imported.portraitType,
              portraitMeta: imported.portraitMeta,
            );
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('已更新「${activeChar.name}」的动态立绘')),
        );
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('保存立绘失败：$e')),
        );
      }
    } else {
      await showCustomBackgroundSheet(
        context,
        characterId: activeChar.id,
        characterName: activeChar.name,
        initialScope: CustomBackgroundScope.characterChat,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final activeChar = widget.character;
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final currentUser = ref.watch(authControllerProvider).user;
    final allCharacters = ref.watch(characterListProvider);
    final session = ref.watch(chatSessionProvider(activeChar.id));
    final controller = ref.read(chatSessionProvider(activeChar.id).notifier);

    final messages = session.messages;
    final latestAssistantId =
        messages.isNotEmpty && messages.last.role == MessageRole.assistant
            ? messages.last.id
            : null;
    final latestStatus = _findLatestStatus(messages);
    final showInspector =
        _manualInspectorOpen ?? isUltraWideTavernDesktop(context);

    final screenW = MediaQuery.sizeOf(context).width;
    final portraitWingWidth = (screenW * 0.30).clamp(310.0, 420.0);

    final customChatBg = prefs.resolveChatBackground(activeChar.id);
    final customChatMeta = prefs.resolveChatBackgroundMeta(activeChar.id);
    final hasCustomBg = customChatBg != null && customChatBg.trim().isNotEmpty;

    return Scaffold(
      key: const Key('desktop_chat_stage'),
      backgroundColor: tokens.scaffoldBg,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 全屏剧场氛围环境背景（优先使用自定义聊天背景，否则使用当前主题 1080P 高清壁纸 + 8 系特效）
          _DesktopChatEnvironmentBackdrop(
            preset: prefs.preset,
            character: activeChar,
            customBackgroundUrl: hasCustomBg ? customChatBg : null,
            customBackgroundMeta: hasCustomBg ? customChatMeta : null,
            dimOpacity: prefs.backdropDim,
            effectLevel: prefs.effectLevel,
            enableBreathing: prefs.portraitBreathing,
          ),

          // 2. 三栏 Galgame 电影级剧场布局
          SafeArea(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 左翼：角色动态立绘专属展示舞台（0 气泡遮挡！）
                  if (_showPortraitWing) ...[
                    SizedBox(
                      width: portraitWingWidth,
                      child: _DesktopPortraitTheaterWing(
                        character: activeChar,
                        allCharacters: allCharacters,
                        latestStatus: latestStatus,
                        isGenerating: session.isGenerating,
                        enableBreathing: prefs.portraitBreathing,
                        live2dController: widget.live2dController,
                        onBackHome: () {
                          if (context.canPop()) {
                            context.pop();
                          } else {
                            context.go('/');
                          }
                        },
                        onSwitchCharacter: (nextId) {
                          if (nextId != activeChar.id) {
                            context.go('/chat/$nextId');
                          }
                        },
                        onImportPortrait: () =>
                            _handleImportDynamicPortrait(activeChar),
                        onCustomBackground: () => showCustomBackgroundSheet(
                          context,
                          characterId: activeChar.id,
                          characterName: activeChar.name,
                          initialScope: CustomBackgroundScope.characterChat,
                        ),
                        onCollapseWing: () {
                          HapticFeedback.selectionClick();
                          setState(() => _showPortraitWing = false);
                        },
                      ),
                    ),
                    const SizedBox(width: 14),
                  ],

                  // 中枢：黄金阅读宽度剧场对话主舞台
                  Expanded(
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 840),
                        child: GlassSurface(
                          blur: (prefs.glassBlur + 2).clamp(10.0, 20.0),
                          color: tokens.surfaceElevated.withOpacityCompat(
                            tokens.isDark ? 0.68 : 0.78,
                          ),
                          borderColor: activeChar.accentColor
                              .withOpacityCompat(tokens.isDark ? 0.30 : 0.25),
                          borderRadius: BorderRadius.circular(24),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacityCompat(
                                tokens.isDark ? 0.36 : 0.08,
                              ),
                              blurRadius: 28,
                              offset: const Offset(0, 10),
                            ),
                          ],
                          child: Column(
                            children: [
                              // 中枢剧场顶栏
                              _DesktopChatHeaderBar(
                                character: activeChar,
                                session: session,
                                prefs: prefs,
                                showPortraitWing: _showPortraitWing,
                                showInspector: showInspector,
                                onBackHome: () {
                                  if (context.canPop()) {
                                    context.pop();
                                  } else {
                                    context.go('/');
                                  }
                                },
                                onTogglePortraitWing: () {
                                  HapticFeedback.selectionClick();
                                  setState(() =>
                                      _showPortraitWing = !_showPortraitWing);
                                },
                                onSwitchModel: () => showModelSwitcherSheet(
                                  context,
                                  ref,
                                  characterId: activeChar.id,
                                  currentModel: session.activeModelName,
                                  saveImmediately: true,
                                ),
                                onToggleReadingMode: () {
                                  final next = prefs.readingMode ==
                                          ReadingMode.immersive
                                      ? ReadingMode.bubble
                                      : ReadingMode.immersive;
                                  ref
                                      .read(uiPreferencesProvider.notifier)
                                      .setReadingMode(next);
                                },
                                onToggleInspector: () {
                                  HapticFeedback.selectionClick();
                                  setState(
                                    () => _manualInspectorOpen = !showInspector,
                                  );
                                },
                              ),

                              Divider(
                                height: 1,
                                color: tokens.glassBorder,
                              ),

                              // 中部对话流（100% 共享 ChatMessageItem 与全部操作能力）
                              Expanded(
                                child: GestureDetector(
                                  onTap: () => FocusScope.of(context).unfocus(),
                                  child: ListView.builder(
                                    reverse: true,
                                    addAutomaticKeepAlives: false,
                                    physics: const BouncingScrollPhysics(),
                                    padding: const EdgeInsets.fromLTRB(
                                      10,
                                      14,
                                      10,
                                      14,
                                    ),
                                    itemCount: messages.length +
                                        (session.hasMoreHistory ? 1 : 0),
                                    itemBuilder: (context, reversedIndex) {
                                      if (session.hasMoreHistory &&
                                          reversedIndex == messages.length) {
                                        return Padding(
                                          padding: const EdgeInsets.fromLTRB(
                                            16,
                                            6,
                                            16,
                                            12,
                                          ),
                                          child: Center(
                                            child: InkWell(
                                              borderRadius:
                                                  BorderRadius.circular(999),
                                              onTap: session.isLoadingMore
                                                  ? null
                                                  : controller
                                                      .loadOlderMessages,
                                              child: Container(
                                                padding:
                                                    const EdgeInsets.symmetric(
                                                  horizontal: 14,
                                                  vertical: 7,
                                                ),
                                                decoration: BoxDecoration(
                                                  color: tokens.surfaceElevated
                                                      .withOpacityCompat(0.90),
                                                  borderRadius:
                                                      BorderRadius.circular(999),
                                                  border: Border.all(
                                                    color: tokens.glassBorder,
                                                  ),
                                                ),
                                                child: Row(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    if (session
                                                        .isLoadingMore) ...[
                                                      SizedBox(
                                                        width: 12,
                                                        height: 12,
                                                        child:
                                                            CircularProgressIndicator(
                                                          strokeWidth: 1.8,
                                                          color: activeChar
                                                              .accentColor,
                                                        ),
                                                      ),
                                                      const SizedBox(width: 7),
                                                      Text(
                                                        '正在加载更早记录…',
                                                        style: TextStyle(
                                                          fontSize: 12,
                                                          color: tokens
                                                              .secondaryText,
                                                        ),
                                                      ),
                                                    ] else ...[
                                                      Icon(
                                                        Icons.history_rounded,
                                                        size: 14,
                                                        color: activeChar
                                                            .accentColor,
                                                      ),
                                                      const SizedBox(width: 5),
                                                      Text(
                                                        '加载更早的对话记录',
                                                        style: TextStyle(
                                                          fontSize: 12,
                                                          fontWeight:
                                                              FontWeight.w600,
                                                          color: tokens
                                                              .primaryText,
                                                        ),
                                                      ),
                                                    ],
                                                  ],
                                                ),
                                              ),
                                            ),
                                          ),
                                        );
                                      }
                                      final msgIndex =
                                          messages.length - 1 - reversedIndex;
                                      final msg = messages[msgIndex];
                                      final activePortraitType =
                                          activeChar.effectivePortraitType;
                                      var allowDynamicAvatar = true;
                                      if (msg.role == MessageRole.assistant &&
                                          activePortraitType ==
                                              PortraitMediaType.live2d) {
                                        allowDynamicAvatar =
                                            msg.id == latestAssistantId;
                                      }
                                      return ChatMessageItem(
                                        key: ValueKey(msg.id),
                                        message: msg,
                                        characterName: activeChar.name,
                                        characterPortrait:
                                            activeChar.avatarMediaSource,
                                        characterPortraitType:
                                            activePortraitType,
                                        characterPortraitMeta:
                                            activeChar.portraitMeta,
                                        enableDynamicCharacterAvatar:
                                            allowDynamicAvatar,
                                        userName: currentUser?.nickname,
                                        userAvatar: currentUser?.avatarUrl,
                                        accentColor: activeChar.accentColor,
                                        isLatestAssistant:
                                            msg.id == latestAssistantId,
                                        prefs: prefs,
                                        onSwipeBranch: (delta) =>
                                            controller.swipeBranch(
                                          msg.id,
                                          delta,
                                        ),
                                        onRegenerate: controller
                                            .regenerateLastAssistantMessage,
                                        onEdit: (newText) =>
                                            controller.editMessage(
                                          msg.id,
                                          newText,
                                        ),
                                        onDelete: () =>
                                            controller.deleteMessage(msg.id),
                                      );
                                    },
                                  ),
                                ),
                              ),

                              // 底部创作输入台（支持 Enter 发送 / Shift+Enter 换行 + 快捷符号 + 语音）
                              ChatInputBar(
                                isGenerating: session.isGenerating,
                                accentColor: activeChar.accentColor,
                                blur: prefs.glassBlur,
                                onSend: controller.sendUserMessage,
                                onSendVoice: (sec, path) =>
                                    controller.sendVoiceMessage(
                                  durationSec: sec,
                                  filePath: path,
                                ),
                                onStop: controller.stopGeneration,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),

                  // 右翼：常驻可折叠会话与世界书控制台（100% 复用 SessionControlDrawer）
                  if (showInspector) ...[
                    const SizedBox(width: 14),
                    SizedBox(
                      width: 328,
                      child: SessionControlDrawer(
                        character: activeChar,
                        live2dController: widget.live2dController,
                        embedded: true,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 桌面端聊天室全局环境氛围底衬
class _DesktopChatEnvironmentBackdrop extends StatelessWidget {
  const _DesktopChatEnvironmentBackdrop({
    required this.preset,
    required this.character,
    required this.customBackgroundUrl,
    required this.customBackgroundMeta,
    required this.dimOpacity,
    required this.effectLevel,
    required this.enableBreathing,
  });

  final TavernThemePreset preset;
  final CharacterCardModel character;
  final String? customBackgroundUrl;
  final Map<String, dynamic>? customBackgroundMeta;
  final double dimOpacity;
  final AmbientEffectLevel effectLevel;
  final bool enableBreathing;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final cleanCustom = customBackgroundUrl?.trim();
    final hasCustom = cleanCustom != null && cleanCustom.isNotEmpty;
    final source = hasCustom ? cleanCustom : preset.wallpaperAsset;
    final meta = hasCustom
        ? (customBackgroundMeta != null && customBackgroundMeta!.isNotEmpty
            ? PortraitMediaMeta.fromJson(customBackgroundMeta)
            : PortraitMediaMeta(mediaUrl: cleanCustom))
        : null;
    final isDynamic = PortraitMediaTypeExt.inferFromUrl(source).isDynamic;
    final useWideDynamicStage =
        TavernPortraitImage.isBuiltInPortraitDynamic(source);

    if (!hasCustom && !tokens.hasHomeHeroBanner) {
      return ColoredBox(color: tokens.scaffoldBg);
    }

    Widget bg = useWideDynamicStage
        ? WideDynamicPortraitStage(
            animatedSource: source,
            portraitAlignment: const Alignment(0.0, 0.0),
            blurSigma: 26.0,
            backdropDim: tokens.isDark ? 0.28 : 0.12,
          )
        : TavernPortraitImage(
            source: source,
            portraitMeta: meta,
            enableVideo: true,
            enableLive2d: false,
            interactive: false,
            maxDecodeWidth: isDynamic ? null : 1920,
            alignment: hasCustom ? Alignment.center : preset.wallpaperAlignment,
            fit: BoxFit.cover,
          );

    if (enableBreathing && !isDynamic) {
      bg = LivingPortraitMotion(
        enabled: true,
        maxScale: 1.028,
        maxOffsetY: 3.0,
        child: bg,
      );
    }

    final overlayBase = tokens.isDark ? Colors.black : tokens.scaffoldBg;
    final alpha = tokens.isDark
        ? (dimOpacity + 0.08).clamp(0.28, 0.86)
        : (dimOpacity + 0.16).clamp(0.36, 0.88);

    return Stack(
      fit: StackFit.expand,
      children: [
        ColoredBox(color: tokens.scaffoldBg),
        RepaintBoundary(child: bg),
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  overlayBase.withOpacityCompat(alpha * 0.86),
                  overlayBase.withOpacityCompat(alpha),
                ],
              ),
            ),
          ),
        ),
        if (preset.ambientEffect != ThemeAmbientEffectType.none &&
            effectLevel != AmbientEffectLevel.minimal)
          ThemeAmbientOverlay(
            effectType: preset.ambientEffect,
            primaryColor: character.accentColor,
            secondaryColor: tokens.secondaryAccent,
            particleCount: 24,
            isDark: tokens.isDark,
            level: effectLevel,
          ),
      ],
    );
  }
}

/// 左翼：无消息遮挡的角色动态 / Live2D / 2.5D 微呼吸专属立绘舞台
class _DesktopPortraitTheaterWing extends StatelessWidget {
  const _DesktopPortraitTheaterWing({
    required this.character,
    required this.allCharacters,
    required this.latestStatus,
    required this.isGenerating,
    required this.enableBreathing,
    required this.live2dController,
    required this.onBackHome,
    required this.onSwitchCharacter,
    required this.onImportPortrait,
    required this.onCustomBackground,
    required this.onCollapseWing,
  });

  final CharacterCardModel character;
  final List<CharacterCardModel> allCharacters;
  final CharacterStatusData? latestStatus;
  final bool isGenerating;
  final bool enableBreathing;
  final TavernLive2dController live2dController;
  final VoidCallback onBackHome;
  final ValueChanged<String> onSwitchCharacter;
  final VoidCallback onImportPortrait;
  final VoidCallback onCustomBackground;
  final VoidCallback onCollapseWing;

  @override
  Widget build(BuildContext context) {
    final activeType = character.effectivePortraitType;
    final isDynamic = activeType.isDynamic;
    final affinity = (latestStatus?.affinity ?? character.initialAffinity)
        .clamp(0, 100);
    final location = (latestStatus?.location.isNotEmpty ?? false)
        ? latestStatus!.location
        : character.initialLocation;
    final mood = latestStatus?.mood ?? '';

    Widget portrait = TavernPortraitImage(
      source: character.portraitAssetOrUrl ??
          TavernPortraitImage.seraphinaPortrait,
      portraitType: activeType,
      portraitMeta: character.portraitMeta,
      enableVideo: true,
      enableLive2d: true,
      interactive: character.portraitMeta.interactive,
      maxDecodeWidth: isDynamic ? null : 1600,
      live2dController: live2dController,
      alignment: const Alignment(0, -0.32),
      fallbackColors: character.themeColors,
    );

    if (enableBreathing && !isDynamic) {
      portrait = LivingPortraitMotion(
        enabled: true,
        maxScale: 1.036,
        maxOffsetY: 3.5,
        child: portrait,
      );
    }

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(24),
        border: Border.all(
          color: character.accentColor.withOpacityCompat(0.48),
          width: 1.3,
        ),
        boxShadow: [
          BoxShadow(
            color: character.accentColor.withOpacityCompat(0.22),
            blurRadius: 28,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 1. 全高无遮挡角色动态立绘 / Live2D
          RepaintBoundary(child: portrait),

          // 2. 顶部与底部柔光渐隐（中间绝不遮挡人物表情与立绘细节！）
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.16, 0.62, 1.0],
                  colors: [
                    Colors.black.withOpacityCompat(0.42),
                    Colors.transparent,
                    Colors.transparent,
                    Colors.black.withOpacityCompat(0.88),
                  ],
                ),
              ),
            ),
          ),

          // 3. 顶部快捷返回大厅 + 角色快切下拉 + 收起立绘台
          Positioned(
            top: 12,
            left: 12,
            right: 12,
            child: Row(
              children: [
                GestureDetector(
                  onTap: onBackHome,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withOpacityCompat(0.48),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: Colors.white.withOpacityCompat(0.24),
                      ),
                    ),
                    child: const Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.arrow_back_ios_new_rounded,
                          size: 13,
                          color: Colors.white,
                        ),
                        SizedBox(width: 4),
                        Text(
                          '返回大厅',
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const Spacer(),
                if (allCharacters.length > 1)
                  PopupMenuButton<String>(
                    tooltip: '切换同书架其他角色',
                    onSelected: onSwitchCharacter,
                    itemBuilder: (_) => allCharacters.map((c) {
                      return PopupMenuItem<String>(
                        value: c.id,
                        child: Row(
                          children: [
                            TavernUserAvatar(
                              source: c.avatarMediaSource,
                              fallbackText: c.name,
                              accentColor: c.accentColor,
                              radius: 13,
                              enableDynamicMedia: false,
                              useDefaultUserAvatarFallback: false,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                c.name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: c.id == character.id
                                      ? FontWeight.w800
                                      : FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }).toList(),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: Colors.black.withOpacityCompat(0.48),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: Colors.white.withOpacityCompat(0.24),
                        ),
                      ),
                      child: const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.swap_horiz_rounded,
                            size: 14,
                            color: Colors.white,
                          ),
                          SizedBox(width: 3),
                          Text(
                            '换角色',
                            style: TextStyle(
                              fontSize: 11,
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: '收起立绘舞台（宽屏纯享阅读）',
                  visualDensity: VisualDensity.compact,
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black.withOpacityCompat(0.48),
                  ),
                  onPressed: onCollapseWing,
                  icon: const Icon(
                    Icons.chevron_left_rounded,
                    size: 18,
                    color: Colors.white,
                  ),
                ),
              ],
            ),
          ),

          // 4. 底部 Galgame 角色名牌 + 实时好感度/地点/心境浮岛 + 立绘快捷操作
          Positioned(
            left: 14,
            right: 14,
            bottom: 14,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    if (character.dynamicBadgeLabel != null) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: character.accentColor.withOpacityCompat(0.90),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          character.dynamicBadgeLabel!,
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (isGenerating)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withOpacityCompat(0.55),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: character.accentColor.withOpacityCompat(0.65),
                          ),
                        ),
                        child: const Text(
                          '✦ 正在回应中…',
                          style: TextStyle(
                            fontSize: 10,
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  character.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                    color: Colors.white,
                    letterSpacing: 0.6,
                    shadows: [
                      Shadow(blurRadius: 12, color: Color(0xCC000000)),
                    ],
                  ),
                ),
                Text(
                  character.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12.2,
                    fontWeight: FontWeight.w600,
                    color: Color.lerp(character.accentColor, Colors.white, 0.4),
                  ),
                ),
                const SizedBox(height: 10),
                // 实时状态胶囊（好感度 + 地点 + 心境）
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.black.withOpacityCompat(0.46),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: Colors.white.withOpacityCompat(0.18),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.favorite_rounded,
                            size: 13.5,
                            color: character.accentColor,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '羁绊好感 $affinity',
                            style: const TextStyle(
                              fontSize: 11.2,
                              fontWeight: FontWeight.w700,
                              color: Colors.white,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(999),
                              child: LinearProgressIndicator(
                                value: affinity / 100.0,
                                minHeight: 5,
                                backgroundColor:
                                    Colors.white.withOpacityCompat(0.18),
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  character.accentColor,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(
                            Icons.location_on_outlined,
                            size: 12.5,
                            color: Colors.white.withOpacityCompat(0.75),
                          ),
                          const SizedBox(width: 3),
                          Expanded(
                            child: Text(
                              mood.isNotEmpty ? '$location · $mood' : location,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                color: Colors.white.withOpacityCompat(0.82),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 9),
                // 快捷立绘与背景切换按钮
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          backgroundColor: Colors.black.withOpacityCompat(0.38),
                          side: BorderSide(
                            color: Colors.white.withOpacityCompat(0.24),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(11),
                          ),
                        ),
                        onPressed: onImportPortrait,
                        icon: Icon(
                          Icons.auto_awesome_motion_rounded,
                          size: 14.5,
                          color: character.accentColor,
                        ),
                        label: const Text(
                          '换动态立绘',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.2,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          backgroundColor: Colors.black.withOpacityCompat(0.38),
                          side: BorderSide(
                            color: Colors.white.withOpacityCompat(0.24),
                          ),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 8,
                          ),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(11),
                          ),
                        ),
                        onPressed: onCustomBackground,
                        icon: Icon(
                          Icons.wallpaper_rounded,
                          size: 14.5,
                          color: character.accentColor,
                        ),
                        label: const Text(
                          '换剧场背景',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 11.2,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 桌面端中枢对话剧场顶栏
class _DesktopChatHeaderBar extends StatelessWidget {
  const _DesktopChatHeaderBar({
    required this.character,
    required this.session,
    required this.prefs,
    required this.showPortraitWing,
    required this.showInspector,
    required this.onBackHome,
    required this.onTogglePortraitWing,
    required this.onSwitchModel,
    required this.onToggleReadingMode,
    required this.onToggleInspector,
  });

  final CharacterCardModel character;
  final ChatSessionState session;
  final UiPreferences prefs;
  final bool showPortraitWing;
  final bool showInspector;
  final VoidCallback onBackHome;
  final VoidCallback onTogglePortraitWing;
  final VoidCallback onSwitchModel;
  final VoidCallback onToggleReadingMode;
  final VoidCallback onToggleInspector;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        children: [
          if (!showPortraitWing) ...[
            IconButton(
              tooltip: '返回酒馆大厅',
              visualDensity: VisualDensity.compact,
              onPressed: onBackHome,
              icon: Icon(
                Icons.arrow_back_ios_new_rounded,
                size: 16.5,
                color: tokens.primaryText,
              ),
            ),
            const SizedBox(width: 2),
          ],
          IconButton(
            tooltip: showPortraitWing ? '收起左侧立绘舞台' : '展开左侧立绘舞台',
            visualDensity: VisualDensity.compact,
            onPressed: onTogglePortraitWing,
            icon: Icon(
              showPortraitWing
                  ? Icons.view_sidebar_rounded
                  : Icons.portrait_rounded,
              size: 19,
              color: showPortraitWing ? character.accentColor : tokens.primaryText,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  character.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w800,
                    color: tokens.primaryText,
                  ),
                ),
                Text(
                  session.isGenerating
                      ? '正在为你编织下一段剧情…'
                      : '${character.title} · Enter 发送 / Shift+Enter 换行',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: session.isGenerating
                        ? character.accentColor
                        : tokens.secondaryText,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          // 模型切换胶囊
          GestureDetector(
            onTap: onSwitchModel,
            child: Container(
              constraints: const BoxConstraints(maxWidth: 180),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: character.accentColor.withOpacityCompat(0.14),
                borderRadius: BorderRadius.circular(999),
                border: Border.all(
                  color: character.accentColor.withOpacityCompat(0.36),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.bolt_rounded,
                    size: 13.5,
                    color: character.accentColor,
                  ),
                  const SizedBox(width: 3),
                  Flexible(
                    child: Text(
                      session.lastBilling.isEmpty
                          ? session.activeModelName
                          : session.lastBilling.split('\n').first,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.2,
                        fontWeight: FontWeight.w700,
                        color: tokens.primaryText,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.arrow_drop_down_rounded,
                    size: 16,
                    color: tokens.secondaryText,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 6),
          IconButton(
            tooltip: prefs.readingMode == ReadingMode.immersive
                ? '当前：沉浸小说模式（点击切气泡）'
                : '当前：现代气泡模式（点击切沉浸小说）',
            visualDensity: VisualDensity.compact,
            onPressed: onToggleReadingMode,
            icon: Icon(
              prefs.readingMode == ReadingMode.immersive
                  ? Icons.auto_stories_rounded
                  : Icons.chat_bubble_outline_rounded,
              size: 18.5,
              color: tokens.primaryText,
            ),
          ),
          IconButton(
            tooltip: showInspector ? '收起右侧控制台' : '展开右侧会话与世界书控制台',
            visualDensity: VisualDensity.compact,
            onPressed: onToggleInspector,
            icon: Icon(
              Icons.tune_rounded,
              size: 19,
              color: showInspector ? character.accentColor : tokens.primaryText,
            ),
          ),
        ],
      ),
    );
  }
}
