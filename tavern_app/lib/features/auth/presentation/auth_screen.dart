import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/layout/tavern_responsive.dart';
import '../../../core/platform/desktop_window_helper.dart';
import '../../../core/theme/tavern_theme.dart';
import '../../../shared/widgets/desktop_cinema_fx.dart';
import '../../../shared/widgets/desktop_studio_fx.dart';
import '../../../shared/widgets/tavern_portrait_image.dart';
import '../../../shared/widgets/theme_ambient_effects.dart';
import '../../characters/domain/portrait_media.dart';
import '../../settings/presentation/client_download_sheet.dart';
import 'auth_controller.dart';

/// 登录首页沉浸剧场幕布数据
class _HeroScene {
  const _HeroScene({
    required this.id,
    required this.tag,
    required this.name,
    required this.roleTitle,
    required this.quote,
    required this.assetPath,
    this.wideAssetPath,
    required this.avatarAsset,
    this.thumbAsset,
    required this.accentColor,
    required this.secondaryColor,
    required this.effect,
    required this.alignment,
    this.isDynamic = false,
  });

  final String id;
  final String tag;
  final String name;
  final String roleTitle;
  final String quote;
  final String assetPath;
  /// 电脑宽屏专属横版媒体地址（如 16:9 原生循环 MP4）；未指定时回退 assetPath
  final String? wideAssetPath;
  final String avatarAsset;
  final String? thumbAsset;
  final Color accentColor;
  final Color secondaryColor;
  final ThemeAmbientEffectType effect;
  final Alignment alignment;
  final bool isDynamic;

  String resolveStageAsset({required bool isWideWeb}) {
    if (isWideWeb && (wideAssetPath?.isNotEmpty ?? false)) {
      return wideAssetPath!;
    }
    return assetPath;
  }

  bool get isVideoScene =>
      PortraitMediaTypeExt.inferFromUrl(assetPath) == PortraitMediaType.video ||
      PortraitMediaTypeExt.inferFromUrl(wideAssetPath) ==
          PortraitMediaType.video;
}

const List<_HeroScene> _kHeroScenes = [
  _HeroScene(
    id: 'starlight_oracle',
    tag: '动态 MP4',
    name: '星海圣咏 · 晶蝶神谕',
    roleTitle: '星环圣殿 · 光羽守护神女',
    quote: '「愿这片星海中的璀璨光芒，永远守护着你。」',
    assetPath: TavernPortraitImage.starlightOraclePortraitVideo,
    wideAssetPath: TavernPortraitImage.starlightOracleWideVideo,
    avatarAsset: TavernPortraitImage.starlightOraclePortraitPoster,
    thumbAsset: TavernPortraitImage.starlightOracleWidePoster,
    accentColor: Color(0xFFF48FB1),
    secondaryColor: Color(0xFFF5D08A),
    effect: ThemeAmbientEffectType.sacredFeathers,
    alignment: Alignment(0, -0.22),
    isDynamic: true,
  ),
  _HeroScene(
    id: 'astral_neko',
    tag: '2K 动态 MP4',
    name: '星穹幻喵 · 异瞳星魅',
    roleTitle: '星渊观测台 · 异瞳棱镜猫娘',
    quote: '「异瞳星轨已经锁定你啦——伸出手，今夜这片星海的秘密都归你一个人哦♪」',
    assetPath: TavernPortraitImage.astralNekoPortraitVideo,
    wideAssetPath: TavernPortraitImage.astralNekoWideWallpaper,
    avatarAsset: TavernPortraitImage.astralNekoPortraitPoster,
    thumbAsset: TavernPortraitImage.astralNekoWideWallpaper,
    accentColor: Color(0xFF8B6CFF),
    secondaryColor: Color(0xFFFFC857),
    effect: ThemeAmbientEffectType.stardust,
    alignment: Alignment(0, -0.18),
    isDynamic: true,
  ),
  _HeroScene(
    id: 'sakura_live',
    tag: '动态立绘',
    name: '星野 奏',
    roleTitle: '回声地下室 · 草莓汽水主唱',
    quote: '「推门前先听一首草莓汽水味的安可曲吧？今晚的观众席，只留给了你一个人哦。」',
    assetPath: TavernPortraitImage.sakuraBannerAnimated,
    avatarAsset: TavernPortraitImage.sakuraBanner,
    accentColor: Color(0xFFFB7299),
    secondaryColor: Color(0xFFFFC1D6),
    effect: ThemeAmbientEffectType.petals,
    alignment: Alignment(0, -0.32),
    isDynamic: true,
  ),
  _HeroScene(
    id: 'moonlit_tavern',
    tag: '1080P 典藏',
    name: '月夜彩窗 · 墨屿观测室',
    roleTitle: '星穹彩窗 · 深夜独酌',
    quote: '「星轨今夜偏了三度……你也是被失眠赶来彩绘穹顶下听故事的人吗？」',
    assetPath: TavernPortraitImage.moonlitTavernWallpaper,
    avatarAsset: TavernPortraitImage.seraphinaPortrait,
    accentColor: Color(0xFFB48CFF),
    secondaryColor: Color(0xFF72D6FF),
    effect: ThemeAmbientEffectType.stardust,
    alignment: Alignment(-0.1, -0.15),
  ),
  _HeroScene(
    id: 'cyber_neon',
    tag: '1080P 赛博',
    name: '霓虹幻夜 · 地下情报屋',
    roleTitle: '雨夜霓虹 · 神秘店主',
    quote: '「打烊前十分钟踩点进门——先喝杯加冰的，今晚你想用什么故事来换秘密？」',
    assetPath: TavernPortraitImage.cyberNeonWallpaper,
    avatarAsset: TavernPortraitImage.kurohaPortrait,
    accentColor: Color(0xFFFF3E9D),
    secondaryColor: Color(0xFF00E5FF),
    effect: ThemeAmbientEffectType.cyberGlow,
    alignment: Alignment(0.0, -0.12),
  ),
  _HeroScene(
    id: 'silver_butler',
    tag: '心动男神',
    name: '银曜执事 · 皇室花房',
    roleTitle: '鎏金茶席 · 温柔守候',
    quote: '「夜露微凉，我为您温好了大吉岭红茶。今夜想翻开哪一页只属于我们的剧本？」',
    assetPath: TavernPortraitImage.silverButlerPortrait,
    avatarAsset: TavernPortraitImage.silverButlerPortrait,
    accentColor: Color(0xFFD9A441),
    secondaryColor: Color(0xFF72C69B),
    effect: ThemeAmbientEffectType.stardust,
    alignment: Alignment(0, -0.30),
  ),
  _HeroScene(
    id: 'aurora_snow',
    tag: '1080P 极光',
    name: '极光雪夜 · 冰原营火',
    roleTitle: '凛冬星河 · 围炉夜话',
    quote: '「极光刚升过松林，柴火正旺。坐近一点，把没讲完的旧事慢慢说给我听。」',
    assetPath: TavernPortraitImage.auroraSnowWallpaper,
    avatarAsset: TavernPortraitImage.snowFoxPortrait,
    accentColor: Color(0xFF47E3C2),
    secondaryColor: Color(0xFF60B2FF),
    effect: ThemeAmbientEffectType.snowfall,
    alignment: Alignment(0.05, -0.10),
  ),
];

/// 剧场级二次元立绘毛玻璃登录 / 注册首页
/// - 电脑网页端（宽度 >= 920）：电影级宽屏动态画廊（左侧角色剧场 + 实时台词钩子 + 剧幕胶片切换 + 鼠标 3D 视差；右侧悬浮流光琉璃登录岛）
/// - 手机竖屏端（宽度 < 920）：顶部无遮挡沉浸动态海报剧场 + 悬浮角色心语气泡 + 下方柔雾毛玻璃登录卡片
class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key});

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen>
    with SingleTickerProviderStateMixin {
  bool _isRegisterMode = false;
  bool _obscurePassword = true;
  bool _obscureConfirm = true;
  String _selectedGender = 'female';
  int _sceneIndex = 0; // 默认首屏以双端原生 MP4「星海圣咏 · 晶蝶神谕」影院级入场，支持无缝切换 6 幕剧场
  bool _stageVideoMuted = true; // 默认静音确保全浏览器无障碍自动循环播放，点击右上角可开启神女原声
  final ValueNotifier<Offset> _pointerParallaxNotifier =
      ValueNotifier<Offset>(Offset.zero); // 电脑宽屏鼠标 3D 视差局部通知器 (-1..1)，避免触发登录表单全树重建

  Timer? _autoSlideTimer;
  late final AnimationController _shimmerController;

  final _nicknameController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmController = TextEditingController();
  final _totpController = TextEditingController();

  final _nicknameFocus = FocusNode();
  final _emailFocus = FocusNode();
  final _passwordFocus = FocusNode();
  final _confirmFocus = FocusNode();
  final _totpFocus = FocusNode();

  bool _localSubmitting = false;
  DateTime? _lastSubmitAt;

  bool get _isWidgetTest =>
      WidgetsBinding.instance.runtimeType.toString().contains('TestWidgets');

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleHardwareEnter);
    _shimmerController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2800),
    );
    if (!_isWidgetTest) {
      _shimmerController.repeat();
      _startAutoSlide();
    }
  }

  void _startAutoSlide() {
    _autoSlideTimer?.cancel();
    if (_isWidgetTest) return;
    _autoSlideTimer = Timer.periodic(const Duration(seconds: 8), (_) {
      if (!mounted) return;
      setState(() {
        _sceneIndex = (_sceneIndex + 1) % _kHeroScenes.length;
      });
    });
  }

  void _selectScene(int idx) {
    if (idx < 0 || idx >= _kHeroScenes.length) return;
    HapticFeedback.selectionClick();
    setState(() => _sceneIndex = idx);
    _startAutoSlide();
  }

  @override
  void dispose() {
    _pointerParallaxNotifier.dispose();
    HardwareKeyboard.instance.removeHandler(_handleHardwareEnter);
    _autoSlideTimer?.cancel();
    _shimmerController.dispose();
    _nicknameController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _confirmController.dispose();
    _totpController.dispose();
    _nicknameFocus.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    _confirmFocus.dispose();
    _totpFocus.dispose();
    super.dispose();
  }

  void _toggleMode(bool toRegister) {
    if (_isRegisterMode == toRegister) return;
    ref.read(authControllerProvider.notifier).clearError();
    setState(() => _isRegisterMode = toRegister);
  }

  void _selectGender(String gender) {
    setState(() {
      _selectedGender = gender;
      // 选性别时自动呼应最戳人的沉浸场景
      if (gender == 'female') {
        final idx = _kHeroScenes.indexWhere((s) => s.id == 'silver_butler');
        if (idx >= 0) _sceneIndex = idx; // 银曜执事 · 心动男神
      } else if (gender == 'male') {
        final idx = _kHeroScenes.indexWhere((s) => s.id == 'astral_neko');
        if (idx >= 0) _sceneIndex = idx; // 星穹幻喵 · 男生旗舰动态 MP4 + 真 2K 横版
      }
    });
    _startAutoSlide();
  }

  bool _isComposing(TextEditingController ctrl) {
    final c = ctrl.value.composing;
    return c.isValid && !c.isCollapsed;
  }

  /// 桌面端全局 Enter / 小键盘 Enter 键盘处理器：
  /// 彻底避免 CallbackShortcuts 吞掉输入框按键导致密码框按回车无反应，同时解决点击背景失焦后回车失效问题。
  bool _handleHardwareEnter(KeyEvent event) {
    if (!mounted) return false;
    if (event is! KeyDownEvent) return false;
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return false;
    }
    if (HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed ||
        HardwareKeyboard.instance.isAltPressed) {
      return false;
    }
    // 顶部有弹窗（如风格工坊对话框）打开时不抢占回车
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) {
      return false;
    }

    final authState = ref.read(authControllerProvider);
    if (authState.isSubmitting || _localSubmitting) return true;

    final primary = FocusManager.instance.primaryFocus;
    // 中文输入法选词组词中，让出回车给输入法正常上屏
    if (primary == _nicknameFocus && _isComposing(_nicknameController)) {
      return false;
    }
    if (primary == _emailFocus && _isComposing(_emailController)) {
      return false;
    }
    if (primary == _passwordFocus && _isComposing(_passwordController)) {
      return false;
    }
    if (primary == _confirmFocus && _isComposing(_confirmController)) {
      return false;
    }
    if (primary == _totpFocus && _isComposing(_totpController)) {
      return false;
    }

    if (authState.requires2fa) {
      _submit();
      return true;
    }

    if (primary == _nicknameFocus) {
      _emailFocus.requestFocus();
      return true;
    }
    if (primary == _emailFocus) {
      if (!_isRegisterMode && _passwordController.text.isNotEmpty) {
        _submit();
      } else {
        _passwordFocus.requestFocus();
      }
      return true;
    }
    if (primary == _passwordFocus) {
      if (_isRegisterMode) {
        _confirmFocus.requestFocus();
      } else {
        _submit();
      }
      return true;
    }
    if (primary == _confirmFocus || primary == _totpFocus) {
      _submit();
      return true;
    }

    // 焦点在空白处或浏览器自动填充完毕后直接按 Enter，立即进入墨屿酒馆
    _submit();
    return true;
  }

  Future<void> _submit() async {
    if (_localSubmitting) return;
    final now = DateTime.now();
    if (_lastSubmitAt != null &&
        now.difference(_lastSubmitAt!) < const Duration(milliseconds: 280)) {
      return;
    }
    final authState = ref.read(authControllerProvider);
    if (authState.isSubmitting) return;
    _localSubmitting = true;
    _lastSubmitAt = now;
    try {
      FocusScope.of(context).unfocus();
      final notifier = ref.read(authControllerProvider.notifier);

      if (authState.requires2fa) {
        await notifier.verifyTwoFactorLogin(_totpController.text);
        return;
      }

      if (_isRegisterMode) {
        await notifier.register(
          nickname: _nicknameController.text,
          email: _emailController.text,
          password: _passwordController.text,
          confirmPassword: _confirmController.text,
          gender: _selectedGender,
        );
      } else {
        final ok = await notifier.login(
          email: _emailController.text,
          password: _passwordController.text,
        );
        if (mounted && !ok && ref.read(authControllerProvider).requires2fa) {
          _totpController.clear();
        }
      }
    } finally {
      _localSubmitting = false;
    }
  }

  String _greetingText() {
    final h = DateTime.now().hour;
    if (h < 6) return '深夜酒馆 · 灯火犹温';
    if (h < 11) return '早安旅人 · 晨光初照';
    if (h < 18) return '午后茶歇 · 静候赴约';
    return '暮色降临 · 酒馆已亮灯';
  }

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final prefs = ref.watch(uiPreferencesProvider);
    final authState = ref.watch(authControllerProvider);
    final scene = _kHeroScenes[_sceneIndex];
    final size = MediaQuery.sizeOf(context);
    final isWideWeb = size.width >= 920;

    return Scaffold(
      backgroundColor: const Color(0xFF0A0B14),
      body: Builder(
        builder: (context) {
          Widget bodyContent = MouseRegion(
        onHover: isWideWeb && !_isWidgetTest
            ? (event) {
                if (size.width <= 0 || size.height <= 0) return;
                final nx = ((event.position.dx / size.width) - 0.5) * 2.0;
                final ny = ((event.position.dy / size.height) - 0.5) * 2.0;
                final prev = _pointerParallaxNotifier.value;
                if ((nx - prev.dx).abs() > 0.025 ||
                    (ny - prev.dy).abs() > 0.025) {
                  _pointerParallaxNotifier.value = Offset(nx, ny);
                }
              }
            : null,
        onExit: isWideWeb
            ? (_) {
                if (_pointerParallaxNotifier.value != Offset.zero) {
                  _pointerParallaxNotifier.value = Offset.zero;
                }
              }
            : null,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // 1. 全屏剧场级 1080P 高清壁纸 / 双端原生 MP4 / 动态 WebP 舞台（带跨幕淡入 + 2.5D 微呼吸 + 桌面端鼠标 3D 视差）
            ValueListenableBuilder<Offset>(
              valueListenable: _pointerParallaxNotifier,
              builder: (context, parallax, _) => _CinemaStageBackdrop(
                scene: scene,
                isWideWeb: isWideWeb,
                parallax: parallax,
                enableBreathing: prefs.portraitBreathing,
                effectLevel: prefs.effectLevel,
                videoMuted: _stageVideoMuted,
              ),
            ),

            // 1.5 Windows 原生桌面端登录幕布三层星尘鼠标视差舞台（仅在场景无自带粒子时启用，避免双套 60fps 粒子叠加）
            if (isWindowsDesktopApp &&
                prefs.effectLevel != AmbientEffectLevel.minimal &&
                scene.effect == ThemeAmbientEffectType.none)
              ValueListenableBuilder<Offset>(
                valueListenable: _pointerParallaxNotifier,
                builder: (context, parallax, _) => DesktopAmbientStardustStage(
                  primaryColor: scene.accentColor,
                  secondaryColor: scene.secondaryColor,
                  isDark: true,
                  parallax: parallax,
                  density: 24,
                ),
              ),

            // 2. 分端专属布局主体（电脑网页宽屏分栏画廊 vs 手机竖屏沉浸剧场）
            SafeArea(
              child: isWideWeb
                  ? _buildDesktopWebLayout(
                      context,
                      tokens: tokens,
                      prefs: prefs,
                      authState: authState,
                      scene: scene,
                    )
                  : _buildMobilePortraitLayout(
                      context,
                      tokens: tokens,
                      prefs: prefs,
                      authState: authState,
                      scene: scene,
                    ),
            ),

            // 3. 顶部右上角悬浮控制栏（主题一键切换 + 电影特效开关）
            SafeArea(
              child: Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: EdgeInsets.only(
                    top: isWideWeb ? 16 : 8,
                    right: isWideWeb ? 24 : 12,
                  ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (scene.isVideoScene &&
                            isSafeForInlineWebVideo(
                              context,
                              isPrimaryStage: true,
                            )) ...[
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: TavernPressScale(
                              pressedScale: 0.94,
                              child: GestureDetector(
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  setState(
                                    () => _stageVideoMuted = !_stageVideoMuted,
                                  );
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 9,
                                    vertical: 5.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withOpacityCompat(0.42),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: (_stageVideoMuted
                                              ? Colors.white
                                              : scene.accentColor)
                                          .withOpacityCompat(0.32),
                                      width: 0.9,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      TavernVectorIcon(
                                        _stageVideoMuted
                                            ? TavernVectorGlyph.volumeOff
                                            : TavernVectorGlyph.volumeUp,
                                        key: const Key('auth_top_mute_icon'),
                                        size: 14,
                                        color: _stageVideoMuted
                                            ? Colors.white
                                            : scene.secondaryColor,
                                      ),
                                      const SizedBox(width: 4.5),
                                      Text(
                                        _stageVideoMuted ? '静音' : '原声',
                                        style: TextStyle(
                                          fontSize: isWideWeb ? 12.4 : 11.2,
                                          color: Colors.white,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 7),
                        ],
                        if (!isWindowsDesktopApp &&
                            (isWideWeb || isTabletTavernLayout(context))) ...[
                          MouseRegion(
                            cursor: SystemMouseCursors.click,
                            child: TavernPressScale(
                              pressedScale: 0.94,
                              child: GestureDetector(
                                key: const Key('auth_top_download_btn'),
                                onTap: () {
                                  HapticFeedback.selectionClick();
                                  showClientDownloadSheet(context);
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                    vertical: 5.5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: Colors.black.withOpacityCompat(0.46),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                      color: scene.secondaryColor
                                          .withOpacityCompat(0.55),
                                      width: 0.95,
                                    ),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      TavernVectorIcon(
                                        TavernVectorGlyph.download,
                                        key: const Key('auth_top_download_icon'),
                                        size: 13.5,
                                        color: scene.secondaryColor,
                                      ),
                                      const SizedBox(width: 4.5),
                                      const Text(
                                        '下载客户端',
                                        style: TextStyle(
                                          fontSize: 12.2,
                                          color: Colors.white,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 7),
                        ],
                        // 特效档位一键快切
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: TavernPressScale(
                          pressedScale: 0.94,
                          child: GestureDetector(
                            onTap: () {
                              HapticFeedback.selectionClick();
                              final levels = AmbientEffectLevel.values;
                              final next = levels[
                                  (levels.indexOf(prefs.effectLevel) + 1) %
                                      levels.length];
                              ref
                                  .read(uiPreferencesProvider.notifier)
                                  .setEffectLevel(next);
                            },
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 9,
                                vertical: 5.5,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacityCompat(0.46),
                                borderRadius: BorderRadius.circular(999),
                                border: Border.all(
                                  color: Colors.white.withOpacityCompat(0.24),
                                  width: 0.9,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  TavernVectorIcon(
                                    TavernVectorGlyph.effectsSpark,
                                    key: const Key('auth_top_effect_icon'),
                                    size: 14,
                                    color: scene.accentColor,
                                  ),
                                  const SizedBox(width: 4.5),
                                  Text(
                                    '特效:${prefs.effectLevel.label}',
                                    style: TextStyle(
                                      fontSize: isWideWeb ? 12.4 : 11.0,
                                      color: Colors.white,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 7),
                      // 全局主题快切胶囊（桌面端呼出高定风格工坊实景悬停画廊，手机端保持一键快切）
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: TavernPressScale(
                          pressedScale: 0.94,
                          child: GestureDetector(
                            onTap: () {
                              HapticFeedback.selectionClick();
                              final notifier =
                                  ref.read(uiPreferencesProvider.notifier);
                              if (isWideWeb) {
                                showDesktopThemePaletteDialog(
                                  context,
                                  currentPreset: prefs.preset,
                                  onSelectPreset: notifier.setPreset,
                                  currentEffectLevel: prefs.effectLevel,
                                  onSelectEffectLevel: notifier.setEffectLevel,
                                );
                              } else {
                                final values = TavernThemePreset.values;
                                final next = values[
                                    (values.indexOf(prefs.preset) + 1) %
                                        values.length];
                                notifier.setPreset(next);
                              }
                            },
                            child: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 148),
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 5.5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withOpacityCompat(0.46),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: scene.accentColor
                                        .withOpacityCompat(0.55),
                                    width: 0.95,
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    TavernVectorIcon(
                                      TavernVectorGlyph.themeStars,
                                      key: const Key('auth_top_theme_icon'),
                                      size: 14,
                                      color: scene.accentColor,
                                    ),
                                    const SizedBox(width: 4.5),
                                    Flexible(
                                      child: Text(
                                        prefs.preset.label,
                                        maxLines: 1,
                                        softWrap: false,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: isWideWeb ? 12.4 : 11.2,
                                          color: Colors.white,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            // 4. 桌面端专属：主题换装星穹光波转场 + 顶部高定琉璃铭牌浮岛
            if (isWideWeb)
              DesktopThemeTransitionOverlay(
                preset: prefs.preset,
                effectLevel: prefs.effectLevel,
              ),
          ],
        ),
      );
          if (isWideWeb) {
            bodyContent = DesktopCursorAuraOverlay(
              primaryColor: scene.accentColor,
              secondaryColor: scene.secondaryColor,
              isDark: true,
              effectLevel: prefs.effectLevel,
              child: bodyContent,
            );
          }
          return bodyContent;
        },
      ),
    );
  }

  /// ───────────────── 电脑网页与横屏平板专属布局（宽屏双栏剧场画廊） ─────────────────
  Widget _buildDesktopWebLayout(
    BuildContext context, {
    required TavernThemeTokens tokens,
    required UiPreferences prefs,
    required AuthState authState,
    required _HeroScene scene,
  }) {
    final screenSize = MediaQuery.sizeOf(context);
    final screenWidth = screenSize.width;
    final screenHeight = screenSize.height;
    final isCompactWidth = screenWidth < 1140;
    final isCompactHeight = screenHeight <= 780;
    final horizontalPad = isCompactWidth
        ? (screenWidth * 0.028).clamp(20.0, 36.0)
        : (screenWidth * 0.045).clamp(28.0, 76.0);
    final verticalPad = isCompactHeight ? 16.0 : 26.0;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1380),
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            horizontalPad,
            verticalPad,
            horizontalPad,
            verticalPad,
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // 左侧 58%：高定二次元故事剧场与沉浸导览（矮横屏自动紧凑防溢出）
              Expanded(
                flex: 12,
                child: LayoutBuilder(
                  builder: (context, leftBox) {
                    final tightH = leftBox.maxHeight < 650;
                    final leftColumn = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize:
                          tightH ? MainAxisSize.min : MainAxisSize.max,
                      children: [
                        // 顶部发光品牌标识与实时氛围灯
                        Row(
                          children: [
                            _BrandEmblem(
                              imageAsset: _resolveBrandIconAsset(prefs),
                              accent: scene.accentColor,
                              size: tightH ? 40 : 46,
                              radius: 14,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Text(
                                        '墨屿酒馆',
                                        style: TextStyle(
                                          fontSize: 22,
                                          fontWeight: FontWeight.w800,
                                          color: Colors.white,
                                          letterSpacing: 1.4,
                                          shadows: [
                                            Shadow(
                                              blurRadius: 14,
                                              color: Color(0xB3000000),
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 9),
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 8,
                                          vertical: 2.5,
                                        ),
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            colors: [
                                              scene.accentColor,
                                              scene.secondaryColor,
                                            ],
                                          ),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                        ),
                                        child: const Text(
                                          'MOYU TAVERN',
                                          style: TextStyle(
                                            fontSize: 11.0,
                                            fontWeight: FontWeight.w800,
                                            color: Colors.white,
                                            letterSpacing: 1.0,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 3),
                                  Row(
                                    children: [
                                      Container(
                                        width: 7,
                                        height: 7,
                                        decoration: const BoxDecoration(
                                          shape: BoxShape.circle,
                                          color: Color(0xFF4ADE80),
                                          boxShadow: [
                                            BoxShadow(
                                              color: Color(0xAA4ADE80),
                                              blurRadius: 8,
                                            ),
                                          ],
                                        ),
                                      ),
                                      const SizedBox(width: 6),
                                      Expanded(
                                        child: Text(
                                          '${_greetingText()} · 推开木门，今夜的故事由你执笔',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12.2,
                                            color: Colors.white
                                                .withOpacityCompat(0.84),
                                            fontWeight: FontWeight.w500,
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

                        if (tightH)
                          const SizedBox(height: 20)
                        else
                          const Spacer(flex: 3),

                        // 中部主视觉标语与当前值班角色剧场信息
                        AnimatedSwitcher(
                          duration: const Duration(milliseconds: 420),
                          switchInCurve: Curves.easeOutCubic,
                          child: Column(
                            key: ValueKey('hero_copy_${scene.id}'),
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 11,
                                  vertical: 4.5,
                                ),
                                decoration: BoxDecoration(
                                  color: Colors.black.withOpacityCompat(0.46),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: scene.accentColor
                                        .withOpacityCompat(0.65),
                                  ),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      scene.isDynamic
                                          ? Icons.auto_awesome_motion_rounded
                                          : Icons.hd_rounded,
                                      size: 13.5,
                                      color: scene.accentColor,
                                    ),
                                    const SizedBox(width: 5),
                                    Text(
                                      '${scene.tag} · ${scene.roleTitle}',
                                      style: const TextStyle(
                                        fontSize: 12.6,
                                        fontWeight: FontWeight.w700,
                                        color: Colors.white,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              SizedBox(height: tightH ? 8 : 12),
                              Text(
                                scene.name,
                                style: TextStyle(
                                  fontSize: tightH ? 30 : 38,
                                  fontWeight: FontWeight.w900,
                                  color: Colors.white,
                                  height: 1.15,
                                  letterSpacing: 1.2,
                                  shadows: const [
                                    Shadow(
                                      blurRadius: 22,
                                      color: Color(0xCC000000),
                                      offset: Offset(0, 4),
                                    ),
                                  ],
                                ),
                              ),
                              SizedBox(height: tightH ? 10 : 14),
                              // 诱人实时角色开场白毛玻璃对话气泡
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxWidth: 520),
                                child: _FloatingQuoteBubble(
                                  scene: scene,
                                  compact: tightH,
                                ),
                              ),
                            ],
                          ),
                        ),

                        SizedBox(height: tightH ? 12 : 18),

                        // 核心特色微光标签组
                        Wrap(
                          spacing: 9,
                          runSpacing: 8,
                          children: [
                            _FeaturePill(
                              icon: Icons.auto_awesome_motion_rounded,
                              label: 'Live2D 与动态立绘',
                              accent: scene.accentColor,
                            ),
                            _FeaturePill(
                              icon: Icons.auto_stories_rounded,
                              label: '无限世界书与长期记忆',
                              accent: scene.secondaryColor,
                            ),
                            _FeaturePill(
                              icon: Icons.palette_rounded,
                              label: '23 套二次元高定装扮',
                              accent: scene.accentColor,
                            ),
                          ],
                        ),

                        if (tightH)
                          const SizedBox(height: 18)
                        else
                          const Spacer(flex: 2),

                        // 底部 5 幕胶片画廊选择器（鼠标悬浮发光，点击无缝换全屏壁纸与特效）
                        SizedBox(
                          height: tightH ? 68 : 82,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            itemCount: _kHeroScenes.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(width: 10),
                            itemBuilder: (context, idx) {
                              final item = _kHeroScenes[idx];
                              final active = idx == _sceneIndex;
                              return _DesktopSceneThumb(
                                scene: item,
                                active: active,
                                onTap: () => _selectScene(idx),
                              );
                            },
                          ),
                        ),
                      ],
                    );

                    if (!tightH) return leftColumn;
                    return SingleChildScrollView(
                      physics: const BouncingScrollPhysics(),
                      child: leftColumn,
                    );
                  },
                ),
              ),

              SizedBox(width: isCompactWidth ? 22 : 36),

              // 右侧 42%：悬浮流光琉璃登录岛（桌面端独享棱镜星轨流光边 + 居中自适应，不遮挡左侧大片立绘）
              Center(
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: isCompactWidth ? 396 : 428,
                  ),
                  child: SingleChildScrollView(
                    physics: const BouncingScrollPhysics(),
                    child: DesktopPrismaticRim(
                      primaryColor: scene.accentColor,
                      secondaryColor: scene.secondaryColor,
                      activeGlow: true,
                      borderRadius: BorderRadius.circular(26),
                      child: _buildAuthGlassCard(
                        context,
                        tokens: tokens,
                        prefs: prefs,
                        authState: authState,
                        scene: scene,
                        isWideWeb: true,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// ───────────────── 手机竖屏端专属布局（顶部沉浸立绘剧场 + 底部流光登录卡） ─────────────────
  Widget _buildMobilePortraitLayout(
    BuildContext context, {
    required TavernThemeTokens tokens,
    required UiPreferences prefs,
    required AuthState authState,
    required _HeroScene scene,
  }) {
    final screenH = MediaQuery.sizeOf(context).height;
    final screenW = MediaQuery.sizeOf(context).width;
    final isUltraCompact = screenW <= 345 || screenH <= 690;
    final isTabletPortrait = screenW >= kTabletTavernBreakpoint;
    final heroStageH = isTabletPortrait
        ? (screenH * 0.24).clamp(232.0, 300.0)
        : (isUltraCompact ? 148.0 : 206.0);

    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragEnd: (details) {
        final vx = details.primaryVelocity ?? 0;
        if (vx < -220) {
          _selectScene((_sceneIndex + 1) % _kHeroScenes.length);
        } else if (vx > 220) {
          _selectScene(
              (_sceneIndex - 1 + _kHeroScenes.length) % _kHeroScenes.length);
        }
      },
      child: SingleChildScrollView(
        physics: const BouncingScrollPhysics(
          parent: AlwaysScrollableScrollPhysics(),
        ),
        padding: EdgeInsets.fromLTRB(
          isTabletPortrait ? 28 : (isUltraCompact ? 14 : 18),
          isTabletPortrait ? 64 : (isUltraCompact ? 42 : 48),
          isTabletPortrait ? 28 : (isUltraCompact ? 14 : 18),
          isTabletPortrait ? 36 : 24,
        ),
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: isTabletPortrait ? 516 : 460,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 1. 手机/平板竖屏顶部通透剧场展台（完整留白呈现动态 WebP / 1080P 角色立绘）
                SizedBox(
                  height: heroStageH,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 顶部品牌徽章 + 标题
                      Row(
                        children: [
                          _BrandEmblem(
                            imageAsset: _resolveBrandIconAsset(prefs),
                            accent: scene.accentColor,
                            size: isUltraCompact ? 42 : 50,
                            radius: 14,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  '墨屿酒馆',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: isUltraCompact ? 20 : 23,
                                    fontWeight: FontWeight.w900,
                                    color: Colors.white,
                                    letterSpacing: 1.0,
                                    shadows: const [
                                      Shadow(
                                        blurRadius: 14,
                                        color: Color(0xCC000000),
                                      ),
                                    ],
                                  ),
                                ),
                                Text(
                                  '推开木门，今夜的故事由你执笔',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: isUltraCompact ? 10.8 : 11.8,
                                    color: Colors.white.withOpacityCompat(0.86),
                                    shadows: const [
                                      Shadow(
                                        blurRadius: 8,
                                        color: Color(0xAA000000),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),

                      const Spacer(),

                      // 角色诱人悬浮心语气泡（点击/左滑切换下一位值班角色）
                      AnimatedSwitcher(
                        duration: const Duration(milliseconds: 350),
                        child: _FloatingQuoteBubble(
                          key: ValueKey('mobile_quote_${scene.id}'),
                          scene: scene,
                          compact: true,
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 10),

                // 2. 手机端场景指示器（支持一键点切 5 幕剧场与动态立绘）
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < _kHeroScenes.length; i++)
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: GestureDetector(
                          onTap: () => _selectScene(i),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 220),
                            margin: const EdgeInsets.symmetric(horizontal: 4),
                            width: i == _sceneIndex ? 24 : 7,
                            height: 6,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(999),
                              color: i == _sceneIndex
                                  ? scene.accentColor
                                  : Colors.white.withOpacityCompat(0.40),
                              boxShadow: i == _sceneIndex
                                  ? [
                                      BoxShadow(
                                        color: scene.accentColor
                                            .withOpacityCompat(0.65),
                                        blurRadius: 8,
                                      ),
                                    ]
                                  : null,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),

                const SizedBox(height: 12),

                // 3. 手机端流光琉璃登录/注册卡
                _buildAuthGlassCard(
                  context,
                  tokens: tokens,
                  prefs: prefs,
                  authState: authState,
                  scene: scene,
                  isWideWeb: false,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _resolveBrandIconAsset(UiPreferences prefs) {
    if (_isRegisterMode && _selectedGender == 'female') {
      return AppIconStyle.blondePrince.previewAsset;
    }
    if (_isRegisterMode && _selectedGender == 'male') {
      return AppIconStyle.girl.previewAsset;
    }
    return prefs.appIconStyle.previewAsset;
  }

  /// 公共流光琉璃登录/注册表单卡片（自适应桌面端与手机端内边距，统一采用高对比暗夜通透琉璃风格以融合剧场背景）
  Widget _buildAuthGlassCard(
    BuildContext context, {
    required TavernThemeTokens tokens,
    required UiPreferences prefs,
    required AuthState authState,
    required _HeroScene scene,
    required bool isWideWeb,
  }) {
    final accent = scene.accentColor;
    final secondary = scene.secondaryColor;
    final cardSurface = const Color(0xBF121526);
    const titleColor = Color(0xFFF9FAFF);
    const subColor = Color(0xFFC5CBE2);

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            accent.withOpacityCompat(0.55),
            Colors.white.withOpacityCompat(0.16),
            secondary.withOpacityCompat(0.45),
          ],
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(0.48),
            blurRadius: 36,
            offset: const Offset(0, 18),
          ),
          BoxShadow(
            color: accent.withOpacityCompat(0.18),
            blurRadius: 28,
            spreadRadius: -4,
          ),
        ],
      ),
      padding: const EdgeInsets.all(1.3),
      child: GlassSurface(
        blur: (prefs.glassBlur + 6).clamp(12.0, 24.0),
        color: cardSurface,
        borderColor: Colors.white.withOpacityCompat(0.10),
        borderRadius: BorderRadius.circular(25),
        padding: EdgeInsets.fromLTRB(
          isWideWeb ? 24 : 18,
          isWideWeb ? 22 : 16,
          isWideWeb ? 24 : 18,
          isWideWeb ? 22 : 18,
        ),
        child: AutofillGroup(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
            if (isWideWeb) ...[
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          authState.requires2fa
                              ? '双重身份核验'
                              : (_isRegisterMode ? '领取你的酒馆通行证' : '欢迎回到墨屿酒馆'),
                          style: const TextStyle(
                            fontSize: 19,
                            fontWeight: FontWeight.w800,
                            color: titleColor,
                            letterSpacing: 0.4,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          _isRegisterMode
                              ? '免费畅享云端存档、自定义角色卡与世界书'
                              : '登录以续写未完的夜色剧情与云端羁绊',
                          style: const TextStyle(
                            fontSize: 12,
                            color: subColor,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
            ],

            if (authState.requires2fa) ...[
              Row(
                children: [
                  Icon(
                    Icons.verified_user_rounded,
                    size: 20,
                    color: accent,
                  ),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      '双重验证 (2FA) 安全核验',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w700,
                        color: titleColor,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                '请打开手机验证器 APP（如 Google / Microsoft Authenticator / Apple 密码），输入 6 位动态验证码，或输入 8 位备用恢复码。',
                style: TextStyle(
                  fontSize: 12.2,
                  height: 1.5,
                  color: subColor,
                ),
              ),
              const SizedBox(height: 14),
              _CinemaTextField(
                controller: _totpController,
                focusNode: _totpFocus,
                hintText: '6 位动态验证码 或 XXXX-XXXX 备用码',
                prefixIcon: Icons.pin_outlined,
                accent: accent,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
              ),
            ] else ...[
              // 登录 / 注册切换滑槽
              Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacityCompat(0.07),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: Colors.white.withOpacityCompat(0.10),
                  ),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: _ModeTabButton(
                        label: '账号登录',
                        selected: !_isRegisterMode,
                        accent: accent,
                        secondary: secondary,
                        onTap: () => _toggleMode(false),
                      ),
                    ),
                    Expanded(
                      child: _ModeTabButton(
                        label: '注册新旅人',
                        selected: _isRegisterMode,
                        accent: accent,
                        secondary: secondary,
                        onTap: () => _toggleMode(true),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 15),

              // 注册专属：酒馆昵称 + 性别选择（自动定制专属主题、APP 图标与剧场角色）
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                child: _isRegisterMode
                    ? Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _CinemaTextField(
                              controller: _nicknameController,
                              focusNode: _nicknameFocus,
                              hintText: '酒馆昵称（对话中 {{user}} 的称呼）',
                              prefixIcon: Icons.badge_outlined,
                              accent: accent,
                              textInputAction: TextInputAction.next,
                              onSubmitted: (_) => _emailFocus.requestFocus(),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: _GenderChoiceTile(
                                    label: '我是男生',
                                    sub: '少女主题 · 默认图标',
                                    icon: Icons.male_rounded,
                                    selected: _selectedGender == 'male',
                                    accent: const Color(0xFF60A5FA),
                                    onTap: () => _selectGender('male'),
                                  ),
                                ),
                                const SizedBox(width: 9),
                                Expanded(
                                  child: _GenderChoiceTile(
                                    label: '我是女生',
                                    sub: '男神主题 · 帅哥图标',
                                    icon: Icons.female_rounded,
                                    selected: _selectedGender == 'female',
                                    accent: const Color(0xFFFB7299),
                                    onTap: () => _selectGender('female'),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      )
                    : const SizedBox.shrink(),
              ),

              // 邮箱输入
              _CinemaTextField(
                controller: _emailController,
                focusNode: _emailFocus,
                hintText: '邮箱地址（如 name@moyubooks.icu）',
                prefixIcon: Icons.alternate_email_rounded,
                keyboardType: TextInputType.emailAddress,
                accent: accent,
                autofillHints: const [AutofillHints.email],
                textInputAction: TextInputAction.next,
                onSubmitted: (_) {
                  if (!_isRegisterMode &&
                      _passwordController.text.isNotEmpty) {
                    _submit();
                  } else {
                    _passwordFocus.requestFocus();
                  }
                },
              ),
              const SizedBox(height: 11),

              // 密码输入
              _CinemaTextField(
                controller: _passwordController,
                focusNode: _passwordFocus,
                hintText: '登录密码（至少 6 位）',
                prefixIcon: Icons.lock_outline_rounded,
                obscureText: _obscurePassword,
                accent: accent,
                autofillHints: [
                  _isRegisterMode
                      ? AutofillHints.newPassword
                      : AutofillHints.password,
                ],
                textInputAction: _isRegisterMode
                    ? TextInputAction.next
                    : TextInputAction.done,
                onSubmitted: (_) {
                  if (_isRegisterMode) {
                    _confirmFocus.requestFocus();
                  } else {
                    _submit();
                  }
                },
                suffixIcon: IconButton(
                  icon: Icon(
                    _obscurePassword
                        ? Icons.visibility_off_outlined
                        : Icons.visibility_outlined,
                    size: 18,
                    color: subColor,
                  ),
                  onPressed: () => setState(
                    () => _obscurePassword = !_obscurePassword,
                  ),
                ),
              ),

              // 注册专属：确认密码
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                child: _isRegisterMode
                    ? Padding(
                        padding: const EdgeInsets.only(top: 11),
                        child: _CinemaTextField(
                          controller: _confirmController,
                          focusNode: _confirmFocus,
                          hintText: '再次确认密码',
                          prefixIcon: Icons.verified_user_outlined,
                          obscureText: _obscureConfirm,
                          accent: accent,
                          autofillHints: const [AutofillHints.newPassword],
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _submit(),
                          suffixIcon: IconButton(
                            icon: Icon(
                              _obscureConfirm
                                  ? Icons.visibility_off_outlined
                                  : Icons.visibility_outlined,
                              size: 18,
                              color: subColor,
                            ),
                            onPressed: () => setState(
                              () => _obscureConfirm = !_obscureConfirm,
                            ),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],

            // 错误提示条
            if (authState.errorMessage != null) ...[
              const SizedBox(height: 11),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: const Color(0x33FF5C6C),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: const Color(0x88FF5C6C),
                  ),
                ),
                child: Text(
                  authState.errorMessage!,
                  style: const TextStyle(
                    fontSize: 12.2,
                    color: Color(0xFFFFB4BD),
                  ),
                ),
              ),
            ],

            const SizedBox(height: 16),

            // 流光扫掠主提交按钮
            _ShimmerActionButton(
              controller: _shimmerController,
              accent: accent,
              secondary: secondary,
              loading: authState.isSubmitting,
              label: authState.requires2fa
                  ? '验证并登录'
                  : (_isRegisterMode ? '创建账号并推门入座' : '进入墨屿酒馆'),
              onTap: authState.isSubmitting ? null : _submit,
            ),

            if (authState.requires2fa) ...[
              const SizedBox(height: 6),
              TextButton(
                onPressed: () {
                  _totpController.clear();
                  ref
                      .read(authControllerProvider.notifier)
                      .cancelTwoFactorLogin();
                },
                child: const Text(
                  '返回重新输入账号密码',
                  style: TextStyle(fontSize: 12.5, color: subColor),
                ),
              ),
            ],

            const SizedBox(height: 10),

            // 游客免登录抢先体验按钮（精致描边玻璃胶囊，提升转化欲望）
            TavernPressScale(
              pressedScale: 0.97,
              child: OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.white,
                  side: BorderSide(
                    color: Colors.white.withOpacityCompat(0.24),
                    width: 0.95,
                  ),
                  backgroundColor: Colors.white.withOpacityCompat(0.06),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 11,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: authState.isSubmitting
                    ? null
                    : () => ref
                        .read(authControllerProvider.notifier)
                        .enterAsGuest(),
                icon: Icon(
                  Icons.explore_rounded,
                  size: 17,
                  color: secondary,
                ),
                label: const Text(
                  '游客免登录抢先体验',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: Color(0xFFE8ECF9),
                  ),
                ),
              ),
            ),
            if (!isWindowsDesktopApp) ...[
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  key: const Key('auth_card_download_clients_btn'),
                  style: TextButton.styleFrom(
                    foregroundColor: const Color(0xFFD5DEF5),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    visualDensity: VisualDensity.compact,
                  ),
                  onPressed: () => showClientDownloadSheet(context),
                  icon: TavernVectorIcon(
                    TavernVectorGlyph.download,
                    size: 14,
                    color: secondary,
                  ),
                  label: const Text(
                    '下载 Windows 桌面版 / 安卓 APK',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFFD5DEF5),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        ),
      ),
    );
  }
}

/// 全屏电影级动态背景舞台（1080P 壁纸 / 动态 WebP + 2.5D 微呼吸 + 桌面端鼠标 3D 视差 + 8 系特效）
class _CinemaStageBackdrop extends StatelessWidget {
  const _CinemaStageBackdrop({
    required this.scene,
    required this.isWideWeb,
    required this.parallax,
    required this.enableBreathing,
    required this.effectLevel,
    required this.videoMuted,
  });

  final _HeroScene scene;
  final bool isWideWeb;
  final Offset parallax;
  final bool enableBreathing;
  final AmbientEffectLevel effectLevel;
  final bool videoMuted;

  @override
  Widget build(BuildContext context) {
    final mobileWeb = isMobileWebViewport(context);
    final decodeW = recommendedBackdropDecodeWidth(
      context,
      desktopMin: 1440,
      desktopMax: 2560,
    );
    final resolvedAsset = scene.resolveStageAsset(isWideWeb: isWideWeb);
    final allowStageVideo =
        isSafeForInlineWebVideo(context, isPrimaryStage: true);
    final stageMediaType = PortraitMediaTypeExt.inferFromUrl(resolvedAsset);
    final isDynamic = stageMediaType == PortraitMediaType.animatedImage ||
        (stageMediaType.isDynamic && allowStageVideo);
    final useWideDynamicStage =
        isWideWeb && TavernPortraitImage.isBuiltInPortraitDynamic(resolvedAsset);

    Widget stageMedia = AnimatedSwitcher(
      duration: Duration(milliseconds: mobileWeb ? 360 : 700),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      child: SizedBox.expand(
        key: ValueKey('stage_img_${scene.id}_wide_${isWideWeb}_$useWideDynamicStage'),
        child: useWideDynamicStage
            ? WideDynamicPortraitStage(
                animatedSource: resolvedAsset,
                backdropSource: scene.avatarAsset,
                portraitAlignment: const Alignment(-0.08, 0.0),
                parallax: parallax,
                blurSigma: 28.0,
                backdropDim: 0.22,
              )
            : TavernPortraitImage(
                source: resolvedAsset,
                enableVideo: allowStageVideo,
                muted: videoMuted,
                maxDecodeWidth: isDynamic ? null : decodeW,
                alignment: scene.alignment,
                fit: BoxFit.cover,
              ),
      ),
    );

    if (enableBreathing && !isDynamic) {
      stageMedia = LivingPortraitMotion(
        enabled: true,
        maxScale: 1.04,
        maxOffsetY: 4.0,
        child: stageMedia,
      );
    }

    // 桌面端鼠标轻柔 3D 视差平移（双层景深舞台内部已自带分层视差，此处仅作用于横版全屏场景）
    if (isWideWeb && !useWideDynamicStage) {
      stageMedia = AnimatedContainer(
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        transform: Matrix4.identity()
          ..translateByDouble(-parallax.dx * 12.0, -parallax.dy * 8.0, 0.0, 1.0)
          ..scaleByDouble(1.045, 1.045, 1.0, 1.0),
        transformAlignment: Alignment.center,
        child: stageMedia,
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: Color(0xFF0A0B14)),

        // 1. 高清 1080P / 双层景深动态 WebP 舞台底图
        RepaintBoundary(child: ClipRect(child: stageMedia)),

        // 2. 分端定向影院级渐隐遮罩：
        //    - 电脑端：双层动态立绘模式下中央 C 位极度通透不发灰，仅左右两侧柔和托底文案与登录卡片
        //    - 手机端：顶部清透完整露脸，中下部丝滑衔接登录卡片
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: isWideWeb
                  ? LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      stops: useWideDynamicStage
                          ? const [0.0, 0.26, 0.62, 1.0]
                          : const [0.0, 0.45, 0.72, 1.0],
                      colors: useWideDynamicStage
                          ? [
                              const Color(0xFF0E0B18).withOpacityCompat(0.46),
                              const Color(0xFF0E0B18).withOpacityCompat(0.04),
                              const Color(0xFF0E0B18).withOpacityCompat(0.16),
                              const Color(0xFF0E0B18).withOpacityCompat(0.66),
                            ]
                          : [
                              const Color(0xFF0A0B16).withOpacityCompat(0.42),
                              const Color(0xFF0A0B16).withOpacityCompat(0.18),
                              const Color(0xFF0A0B16).withOpacityCompat(0.56),
                              const Color(0xFF0A0B16).withOpacityCompat(0.82),
                            ],
                    )
                  : LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      stops: const [0.0, 0.24, 0.56, 1.0],
                      colors: [
                        const Color(0xFF0A0B16).withOpacityCompat(0.32),
                        const Color(0xFF0A0B16).withOpacityCompat(0.14),
                        const Color(0xFF0A0B16).withOpacityCompat(0.62),
                        const Color(0xFF0A0B16).withOpacityCompat(0.90),
                      ],
                    ),
            ),
          ),
        ),

        // 桌面端底部轻暗角，确保左下角色名与台词气泡高对比锐利
        if (isWideWeb)
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  stops: const [0.0, 0.55, 1.0],
                  colors: [
                    const Color(0xFF0A0B16).withOpacityCompat(0.28),
                    Colors.transparent,
                    const Color(0xFF0A0B16).withOpacityCompat(0.76),
                  ],
                ),
              ),
            ),
          ),

        // 3. 主题双色电影氛围柔光漫反射
        IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: RadialGradient(
                center: Alignment(
                  -0.75 + parallax.dx * 0.15,
                  -0.65 + parallax.dy * 0.15,
                ),
                radius: 1.1,
                colors: [
                  scene.accentColor.withOpacityCompat(0.16),
                  Colors.transparent,
                ],
              ),
            ),
          ),
        ),

        // 4. 8 系电影级动态氛围粒子特效（登录页默认拉满高级沉浸氛围，手机网页端精简粒子数兼顾流畅与省电）
        if (effectLevel != AmbientEffectLevel.minimal)
          ThemeAmbientOverlay(
            effectType: scene.effect,
            primaryColor: scene.accentColor,
            secondaryColor: scene.secondaryColor,
            particleCount: isWideWeb ? 30 : (mobileWeb ? 10 : 18),
            isDark: true,
            level: effectLevel,
          ),
      ],
    );
  }
}

/// 品牌发光图标徽章
class _BrandEmblem extends StatelessWidget {
  const _BrandEmblem({
    required this.imageAsset,
    required this.accent,
    required this.size,
    required this.radius,
  });

  final String imageAsset;
  final Color accent;
  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        border: Border.all(
          color: Colors.white.withOpacityCompat(0.62),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: accent.withOpacityCompat(0.45),
            blurRadius: 20,
            spreadRadius: 1,
          ),
        ],
      ),
      clipBehavior: Clip.antiAlias,
      child: Image.asset(
        imageAsset,
        fit: BoxFit.cover,
        cacheWidth: (size * MediaQuery.devicePixelRatioOf(context)).round(),
        filterQuality: FilterQuality.high,
      ),
    );
  }
}

/// 拟真角色开场白诱人毛玻璃对话气泡
class _FloatingQuoteBubble extends StatelessWidget {
  const _FloatingQuoteBubble({
    super.key,
    required this.scene,
    required this.compact,
  });

  final _HeroScene scene;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 11 : 15,
        vertical: compact ? 9 : 12,
      ),
      decoration: BoxDecoration(
        color: const Color(0xB3121528),
        borderRadius: BorderRadius.circular(compact ? 16 : 18),
        border: Border.all(
          color: scene.accentColor.withOpacityCompat(0.42),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(0.32),
            blurRadius: 18,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          TavernUserAvatar(
            source: scene.avatarAsset,
            fallbackText: scene.name,
            accentColor: scene.accentColor,
            radius: compact ? 17 : 21,
            enableDynamicMedia: false,
            borderWidth: 1.4,
          ),
          SizedBox(width: compact ? 9 : 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (compact) ...[
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          scene.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 12.2,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: scene.accentColor.withOpacityCompat(0.28),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          scene.tag,
                          style: TextStyle(
                            fontSize: 11.0,
                            fontWeight: FontWeight.w700,
                            color: scene.secondaryColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 3),
                ],
                Text(
                  scene.quote,
                  maxLines: compact ? 2 : 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: compact ? 11.5 : 13.5,
                    height: 1.42,
                    color: Colors.white.withOpacityCompat(0.92),
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 桌面端核心卖点玻璃徽标
class _FeaturePill extends StatelessWidget {
  const _FeaturePill({
    required this.icon,
    required this.label,
    required this.accent,
  });

  final IconData icon;
  final String label;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6.5),
      decoration: BoxDecoration(
        color: Colors.black.withOpacityCompat(0.42),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: Colors.white.withOpacityCompat(0.18),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: accent),
          const SizedBox(width: 6),
          Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ],
      ),
    );
  }
}

/// 桌面端底部 5 幕剧场胶片缩略卡
class _DesktopSceneThumb extends StatefulWidget {
  const _DesktopSceneThumb({
    required this.scene,
    required this.active,
    required this.onTap,
  });

  final _HeroScene scene;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_DesktopSceneThumb> createState() => _DesktopSceneThumbState();
}

class _DesktopSceneThumbState extends State<_DesktopSceneThumb> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final s = widget.scene;
    final highlight = widget.active || _hovered;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
          width: widget.active ? 142 : 118,
          transform: Matrix4.identity()
            ..translateByDouble(0.0, highlight ? -3.0 : 0.0, 0.0, 1.0),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: widget.active
                  ? s.accentColor
                  : Colors.white.withOpacityCompat(_hovered ? 0.55 : 0.22),
              width: widget.active ? 2.0 : 1.0,
            ),
            boxShadow: widget.active
                ? [
                    BoxShadow(
                      color: s.accentColor.withOpacityCompat(0.42),
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ]
                : null,
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 底层先以极速本地静态立绘垫底，上层异常回退透明以便无缝透出立绘，杜绝深紫空白块
              if (s.thumbAsset != null && s.thumbAsset != s.avatarAsset)
                TavernPortraitImage(
                  source: s.avatarAsset,
                  enableAnimation: false,
                  enableVideo: false,
                  maxDecodeWidth: 320,
                  alignment: const Alignment(0, -0.35),
                ),
              TavernPortraitImage(
                key: Key('auth_scene_thumb_${s.id}'),
                source: s.thumbAsset ?? (s.isDynamic ? s.avatarAsset : s.assetPath),
                enableAnimation: false,
                enableVideo: false,
                maxDecodeWidth: 480,
                alignment: s.alignment,
                fallbackColors:
                    (s.thumbAsset != null && s.thumbAsset != s.avatarAsset)
                        ? const [Colors.transparent, Colors.transparent]
                        : const [
                            Color(0xFF1F163D),
                            Color(0xFF392363),
                            Color(0xFF12182D),
                          ],
              ),
              DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.transparent,
                      Colors.black.withOpacityCompat(0.76),
                    ],
                  ),
                ),
              ),
              Positioned(
                left: 8,
                right: 8,
                bottom: 6,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      s.name.split(' · ').first,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.2,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    Text(
                      s.tag,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11.0,
                        color: widget.active
                            ? s.secondaryColor
                            : Colors.white.withOpacityCompat(0.74),
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 流光扫掠主行动按钮（进入酒馆 CTA）
class _ShimmerActionButton extends StatelessWidget {
  const _ShimmerActionButton({
    required this.controller,
    required this.accent,
    required this.secondary,
    required this.loading,
    required this.label,
    required this.onTap,
  });

  final AnimationController controller;
  final Color accent;
  final Color secondary;
  final bool loading;
  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: onTap == null
          ? SystemMouseCursors.basic
          : SystemMouseCursors.click,
      child: TavernPressScale(
        pressedScale: 0.975,
        enabled: onTap != null,
        child: GestureDetector(
          onTap: onTap,
          child: Container(
          height: 49,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(15),
            gradient: LinearGradient(
              begin: Alignment.centerLeft,
              end: Alignment.centerRight,
              colors: [
                accent,
                Color.lerp(accent, secondary, 0.58)!,
              ],
            ),
            boxShadow: [
              BoxShadow(
                color: accent.withOpacityCompat(0.45),
                blurRadius: 20,
                offset: const Offset(0, 7),
              ),
            ],
          ),
          clipBehavior: Clip.antiAlias,
          child: Stack(
            fit: StackFit.expand,
            children: [
              // 柔和斜向流光扫掠层
              RepaintBoundary(
                child: AnimatedBuilder(
                  animation: controller,
                  builder: (context, _) {
                    final x = -1.4 + controller.value * 2.8;
                    return IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment(x - 0.35, -1),
                            end: Alignment(x + 0.35, 1),
                            colors: [
                              Colors.transparent,
                              Colors.white.withOpacityCompat(0.24),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
              Center(
                child: loading
                    ? const SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(
                          strokeWidth: 2.2,
                          color: Colors.white,
                        ),
                      )
                    : Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w800,
                                color: Colors.white,
                                letterSpacing: 0.6,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          const TavernVectorIcon(
                            TavernVectorGlyph.arrowForward,
                            size: 16.5,
                            color: Colors.white,
                          ),
                        ],
                      ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }
}

class _ModeTabButton extends StatelessWidget {
  const _ModeTabButton({
    required this.label,
    required this.selected,
    required this.accent,
    required this.secondary,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final Color accent;
  final Color secondary;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(vertical: 9),
          decoration: BoxDecoration(
            gradient: selected
                ? LinearGradient(
                    colors: [
                      accent.withOpacityCompat(0.88),
                      Color.lerp(accent, secondary, 0.45)!.withOpacityCompat(0.85),
                    ],
                  )
                : null,
            borderRadius: BorderRadius.circular(11),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: accent.withOpacityCompat(0.32),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          alignment: Alignment.center,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 13.2,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? Colors.white : const Color(0xFFB5BCD4),
            ),
          ),
        ),
      ),
    );
  }
}

class _CinemaTextField extends StatefulWidget {
  const _CinemaTextField({
    required this.controller,
    required this.hintText,
    required this.prefixIcon,
    required this.accent,
    this.focusNode,
    this.obscureText = false,
    this.keyboardType,
    this.textInputAction,
    this.onSubmitted,
    this.autofillHints,
    this.suffixIcon,
  });

  final TextEditingController controller;
  final String hintText;
  final IconData prefixIcon;
  final Color accent;
  final FocusNode? focusNode;
  final bool obscureText;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onSubmitted;
  final Iterable<String>? autofillHints;
  final Widget? suffixIcon;

  @override
  State<_CinemaTextField> createState() => _CinemaTextFieldState();
}

class _CinemaTextFieldState extends State<_CinemaTextField> {
  FocusNode? _internalFocusNode;
  bool _focused = false;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_internalFocusNode ??= FocusNode());

  void _onFocusChanged() {
    if (!mounted) return;
    setState(() => _focused = _effectiveFocusNode.hasFocus);
  }

  @override
  void initState() {
    super.initState();
    _effectiveFocusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(covariant _CinemaTextField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _internalFocusNode)
          ?.removeListener(_onFocusChanged);
      _effectiveFocusNode.addListener(_onFocusChanged);
      _focused = _effectiveFocusNode.hasFocus;
    }
  }

  @override
  void dispose() {
    (widget.focusNode ?? _internalFocusNode)?.removeListener(_onFocusChanged);
    _internalFocusNode?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 180),
      decoration: BoxDecoration(
        color: Colors.white.withOpacityCompat(_focused ? 0.11 : 0.07),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _focused
              ? widget.accent.withOpacityCompat(0.85)
              : Colors.white.withOpacityCompat(0.16),
          width: _focused ? 1.3 : 0.95,
        ),
        boxShadow: _focused
            ? [
                BoxShadow(
                  color: widget.accent.withOpacityCompat(0.22),
                  blurRadius: 12,
                ),
              ]
            : null,
      ),
      child: TextField(
        focusNode: _effectiveFocusNode,
        controller: widget.controller,
        obscureText: widget.obscureText,
        keyboardType: widget.keyboardType,
        textInputAction: widget.textInputAction,
        onSubmitted: widget.onSubmitted,
        autofillHints: widget.autofillHints,
        style: const TextStyle(fontSize: 14, color: Colors.white),
        cursorColor: widget.accent,
        decoration: InputDecoration(
          hintText: widget.hintText,
          hintStyle: TextStyle(
            fontSize: 13,
            color: Colors.white.withOpacityCompat(0.54),
          ),
          prefixIcon: Icon(
            widget.prefixIcon,
            size: 18.5,
            color: _focused
                ? widget.accent
                : Colors.white.withOpacityCompat(0.68),
          ),
          suffixIcon: widget.suffixIcon,
          border: InputBorder.none,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 12,
            vertical: 12.5,
          ),
        ),
      ),
    );
  }
}

class _GenderChoiceTile extends StatelessWidget {
  const _GenderChoiceTile({
    required this.label,
    required this.sub,
    required this.icon,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final String label;
  final String sub;
  final IconData icon;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return TavernPressScale(
      pressedScale: 0.96,
      child: Material(
        color: selected
            ? accent.withOpacityCompat(0.24)
            : Colors.white.withOpacityCompat(0.06),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(13),
          side: BorderSide(
            color: selected
                ? accent
                : Colors.white.withOpacityCompat(0.16),
            width: selected ? 1.4 : 0.9,
          ),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8.5),
            child: Row(
              children: [
                Icon(
                  icon,
                  size: 18,
                  color: selected ? accent : const Color(0xFFB5BCD4),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.2,
                          fontWeight: FontWeight.w700,
                          color: selected ? Colors.white : const Color(0xFFD0D6EA),
                        ),
                      ),
                      Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.0,
                          color: selected ? accent : const Color(0xFF9AA3BE),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
