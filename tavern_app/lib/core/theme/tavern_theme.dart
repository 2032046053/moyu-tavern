import 'dart:convert';
import 'dart:ui';
import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../shared/widgets/theme_ambient_effects.dart';
import '../layout/tavern_responsive.dart';
import '../platform/app_icon_helper.dart';
import '../platform/desktop_window_helper.dart';
import 'chat_bubble_style.dart';
import 'tavern_font.dart';
import 'tavern_font_loader.dart';
import 'tavern_text_style.dart';

export 'chat_bubble_style.dart';
export 'tavern_font.dart';
export 'tavern_font_loader.dart';
export 'tavern_text_style.dart';

/// 可选应用图标样式（支持在设置中一键切换少女款 / 金发二次元帅哥款）
enum AppIconStyle {
  girl, // 默认金发眼镜少女图标
  blondePrince, // 金发二次元帅哥图标
}

extension AppIconStyleMeta on AppIconStyle {
  String get label => switch (this) {
        AppIconStyle.girl => '金发少女 · 默认款',
        AppIconStyle.blondePrince => '金发帅哥 · 心动款',
      };

  String get subtitle => switch (this) {
        AppIconStyle.girl => '经典元气二次元少女图标',
        AppIconStyle.blondePrince => '温柔金发碧眼二次元男神图标',
      };

  String get previewAsset => switch (this) {
        AppIconStyle.girl => 'assets/portraits/app_icon_girl.png',
        AppIconStyle.blondePrince => 'assets/portraits/app_icon_prince.jpg',
      };

  String get webFaviconUrl => switch (this) {
        AppIconStyle.girl => '/favicon.png',
        AppIconStyle.blondePrince => '/app-icon-prince.jpg',
      };
}

/// 阅读排版模式
enum ReadingMode {
  immersive, // 沉浸小说模式（全宽排版、对话高亮）
  bubble, // 现代气泡模式（头像 + 气泡）
  galgame, // Galgame 视觉小说剧场模式（全屏立绘 + 底部台词框 + 3 分支选项）
}

/// 头像挂件样式枚举（对标 B站个性装扮头像框）
enum AvatarFrameStyle {
  starlightOracle, // 星海圣咏粉金神环晶蝶框
  astralPrism, // 星穹幻喵异瞳电光蓝紫金棱镜框
  sakuraMusic, // 音律樱粉双环星徽框
  sweetRibbon, // 甜莓女仆粉金丝带框
  snowKitsune, // 霜雪狐娘冰紫雪花框
  peachBlossom, // 蜜桃精灵暖桃繁花框
  immortalJade, // 青莲谪仙天青玉莲框
  royalGold, // 银曜执事皇室鎏金框
  crimsonRose, // 绯夜公爵暗红玫瑰框
  sunlitCrown, // 圣光王子曜金彩窗框
  emeraldSpade, // 诡牌赌徒翡翠黑金框
  fallenHalo, // 堕羽圣徒霓虹圣环框
  crimsonBlade, // 雨夜浪客霜刃红瞳框
  starlightGold, // 星渊金紫星轨框
  azureHalo, // 碧蓝夏空光环框
  cyberNeon, // 赛博电音霓虹框
  crimsonSeal, // 绯月古卷朱印框
  minimalist, // 极简无挂件
  moonlitWindow, // 月夜彩窗墨紫星月框
  sakuraLattice, // 樱落花窗国风玉樱框
  azureHorizon, // 晴空海道盛夏碧海框
  sunsetGlow, // 暮色余晖落霞鎏金框
  auroraCrystal, // 极光雪夜冰晶极光框
}

/// 全方位二次元特化主题与阅读风格枚举
enum TavernThemePreset {
  starlightOracle, // 星海圣咏 · 晶蝶神谕（双端原生循环 MP4 旗舰动态立绘）
  astralNeko, // 星穹幻喵 · 异瞳星魅（男生旗舰：原片循环 MP4 + 16:9 真 2K 星穹全景）
  bilibiliSakura, // 音律炫彩 · 樱粉潮流（B站装扮风明亮特化）
  sweetMaid, // 甜莓女仆 · 草莓咖啡（软萌粉白二次元特化）
  snowFox, // 霜雪狐娘 · 幻紫绒耳（雪境灵狐紫白特化）
  peachSprite, // 蜜桃精灵 · 盛夏软萌（暖桃温室清新特化）
  immortalSage, // 青莲谪仙 · 水墨清霜（古风谪仙男子天青玉白特化）
  silverButler, // 银曜执事 · 鎏金花房（金发碧眼温柔皇室执事男神特化）
  crimsonDuke, // 绯夜公爵 · 玫瑰月夜（银发红瞳哥特贵公子暗黑浪漫特化）
  goldenPrince, // 圣光王子 · 曜金彩窗（金发蓝绿瞳治愈系美男暖阳特化）
  velvetGambler, // 诡牌赌徒 · 翡翠筹码（金发黑金扑克轻奢坏笑美男特化）
  fallenSeraph, // 堕羽圣徒 · 绯色神明（金环羽翼暗黑病娇艺术美男特化）
  rainRonin, // 雨夜浪客 · 霜刃红瞳（雨夜斗笠银发红瞳战损破碎美男特化）
  animeGlass, // 星穹幻想 · 立绘毛玻璃（深邃二次元立绘风）
  azureArchive, // 碧蓝夏空 · 清新海盐（清爽蓝白二次元特化）
  cyberNeon, // 霓虹电音 · 赛博夜城（暗黑霓虹二次元特化）
  crimsonScroll, // 绯月古卷 · 浮世茶烟（国风二次元暖白特化）
  midnight, // 深空暗夜（纯享极简暗黑）
  moonlitCathedral, // 月夜彩窗 · 墨紫星穹（1080P 全景暗色旗舰）
  sakuraLattice, // 樱落花窗 · 国风璃光（1080P 全景清新亮色）
  azureCrossing, // 晴空海道 · 盛夏蓝湾（1080P 新海诚风亮色）
  sunsetShore, // 暮色余晖 · 落霞海岸（1080P 油画黄昏暖暗）
  auroraSnow, // 极光雪夜 · 冰原营火（1080P 极光冰晶暗色）
}

extension TavernThemePresetMeta on TavernThemePreset {
  /// 是否属于女性向「心动男神 / 老公」专属装扮系列
  bool get isHusbandTheme => switch (this) {
        TavernThemePreset.silverButler ||
        TavernThemePreset.crimsonDuke ||
        TavernThemePreset.goldenPrince ||
        TavernThemePreset.velvetGambler ||
        TavernThemePreset.fallenSeraph ||
        TavernThemePreset.rainRonin ||
        TavernThemePreset.immortalSage =>
          true,
        _ => false,
      };

  /// 是否属于 1080P 电影级二次元全景场景系列
  bool get isScenicWallpaperTheme => switch (this) {
        TavernThemePreset.moonlitCathedral ||
        TavernThemePreset.sakuraLattice ||
        TavernThemePreset.azureCrossing ||
        TavernThemePreset.sunsetShore ||
        TavernThemePreset.auroraSnow =>
          true,
        _ => false,
      };

  /// 每套主题专属的高定 8 系电影级动态氛围特效
  ThemeAmbientEffectType get ambientEffect => switch (this) {
        TavernThemePreset.bilibiliSakura ||
        TavernThemePreset.sweetMaid ||
        TavernThemePreset.sakuraLattice =>
          ThemeAmbientEffectType.petals,
        TavernThemePreset.crimsonDuke ||
        TavernThemePreset.crimsonScroll =>
          ThemeAmbientEffectType.crimsonPetals,
        TavernThemePreset.astralNeko ||
        TavernThemePreset.silverButler ||
        TavernThemePreset.goldenPrince ||
        TavernThemePreset.animeGlass ||
        TavernThemePreset.moonlitCathedral =>
          ThemeAmbientEffectType.stardust,
        TavernThemePreset.snowFox ||
        TavernThemePreset.immortalSage ||
        TavernThemePreset.auroraSnow =>
          ThemeAmbientEffectType.snowfall,
        TavernThemePreset.rainRonin => ThemeAmbientEffectType.nightRain,
        TavernThemePreset.cyberNeon => ThemeAmbientEffectType.cyberGlow,
        TavernThemePreset.starlightOracle ||
        TavernThemePreset.fallenSeraph ||
        TavernThemePreset.velvetGambler =>
          ThemeAmbientEffectType.sacredFeathers,
        TavernThemePreset.peachSprite ||
        TavernThemePreset.azureArchive ||
        TavernThemePreset.azureCrossing ||
        TavernThemePreset.sunsetShore =>
          ThemeAmbientEffectType.sunsetFireflies,
        TavernThemePreset.midnight => ThemeAmbientEffectType.none,
      };

  String get effectBadgeLabel => switch (ambientEffect) {
        ThemeAmbientEffectType.petals => '🌸 樱吹雪',
        ThemeAmbientEffectType.crimsonPetals => '🌹 绯夜玫瑰',
        ThemeAmbientEffectType.stardust => '✨ 星轨极光',
        ThemeAmbientEffectType.snowfall => '❄️ 冰晶雪境',
        ThemeAmbientEffectType.nightRain => '🌧️ 雨夜微岚',
        ThemeAmbientEffectType.cyberGlow => '⚡ 赛博霓虹',
        ThemeAmbientEffectType.sacredFeathers => '🪶 光羽圣辉',
        ThemeAmbientEffectType.sunsetFireflies => '🌇 余晖流萤',
        ThemeAmbientEffectType.none => '🌙 纯净护眼',
      };

  String get label => switch (this) {
        TavernThemePreset.starlightOracle => '星海圣咏',
        TavernThemePreset.astralNeko => '星穹幻喵',
        TavernThemePreset.bilibiliSakura => '音律樱粉',
        TavernThemePreset.sweetMaid => '甜莓女仆',
        TavernThemePreset.snowFox => '霜雪狐娘',
        TavernThemePreset.peachSprite => '蜜桃精灵',
        TavernThemePreset.immortalSage => '青莲谪仙',
        TavernThemePreset.silverButler => '银曜执事',
        TavernThemePreset.crimsonDuke => '绯夜公爵',
        TavernThemePreset.goldenPrince => '圣光王子',
        TavernThemePreset.velvetGambler => '诡牌赌徒',
        TavernThemePreset.fallenSeraph => '堕羽圣徒',
        TavernThemePreset.rainRonin => '雨夜浪客',
        TavernThemePreset.animeGlass => '星穹毛玻璃',
        TavernThemePreset.azureArchive => '碧蓝夏空',
        TavernThemePreset.cyberNeon => '赛博电音',
        TavernThemePreset.crimsonScroll => '绯月古卷',
        TavernThemePreset.midnight => '极简暗夜',
        TavernThemePreset.moonlitCathedral => '月夜彩窗',
        TavernThemePreset.sakuraLattice => '樱落花窗',
        TavernThemePreset.azureCrossing => '晴空海道',
        TavernThemePreset.sunsetShore => '暮色余晖',
        TavernThemePreset.auroraSnow => '极光雪夜',
      };

  String get fullTitle => switch (this) {
        TavernThemePreset.starlightOracle => '星海圣咏 · 晶蝶神谕装扮',
        TavernThemePreset.astralNeko => '星穹幻喵 · 异瞳星魅装扮',
        TavernThemePreset.bilibiliSakura => '音律炫彩 · 樱粉潮流装扮',
        TavernThemePreset.sweetMaid => '甜莓女仆 · 草莓执事装扮',
        TavernThemePreset.snowFox => '霜雪狐娘 · 幻紫雪境装扮',
        TavernThemePreset.peachSprite => '蜜桃精灵 · 盛夏软萌装扮',
        TavernThemePreset.immortalSage => '青莲谪仙 · 水墨清霜装扮',
        TavernThemePreset.silverButler => '银曜执事 · 鎏金花房装扮',
        TavernThemePreset.crimsonDuke => '绯夜公爵 · 玫瑰月夜装扮',
        TavernThemePreset.goldenPrince => '圣光王子 · 曜金彩窗装扮',
        TavernThemePreset.velvetGambler => '诡牌赌徒 · 翡翠筹码装扮',
        TavernThemePreset.fallenSeraph => '堕羽圣徒 · 绯色神明装扮',
        TavernThemePreset.rainRonin => '雨夜浪客 · 霜刃红瞳装扮',
        TavernThemePreset.animeGlass => '星穹幻想 · 立绘毛玻璃装扮',
        TavernThemePreset.azureArchive => '碧蓝夏空 · 清新海盐装扮',
        TavernThemePreset.cyberNeon => '霓虹电音 · 赛博夜城装扮',
        TavernThemePreset.crimsonScroll => '绯月古卷 · 浮世茶烟装扮',
        TavernThemePreset.midnight => '深空暗夜 · 纯享极简阅读',
        TavernThemePreset.moonlitCathedral => '月夜彩窗 · 墨紫星穹典藏',
        TavernThemePreset.sakuraLattice => '樱落花窗 · 国风璃光典藏',
        TavernThemePreset.azureCrossing => '晴空海道 · 盛夏蓝湾典藏',
        TavernThemePreset.sunsetShore => '暮色余晖 · 落霞海岸典藏',
        TavernThemePreset.auroraSnow => '极光雪夜 · 冰原营火典藏',
      };

  String get subtitle => switch (this) {
        TavernThemePreset.starlightOracle =>
          '双端原生循环 MP4 影院动态立绘 · 粉金星穹琉璃 · 光羽圣辉特效',
        TavernThemePreset.astralNeko =>
          '原生无损循环 MP4 异瞳猫耳立绘 · 16:9 真 2K 星穹全景 · 蓝紫曜金四芒星轨',
        TavernThemePreset.bilibiliSakura =>
          'B站同款元气樱粉配色 · 动态 WebP 专属头图 · 樱吹雪特效',
        TavernThemePreset.sweetMaid =>
          '元气双马尾甜莓女仆立绘 · 草莓奶油粉底 · 爱心丝带头像框',
        TavernThemePreset.snowFox =>
          '银发软萌狐耳娘雪境立绘 · 1080P 极光雪境底衬 · 六角冰晶特效',
        TavernThemePreset.peachSprite =>
          '日光温室软萌蜜桃妹子 · 暖桃元气渐变 · 暖金流萤特效',
        TavernThemePreset.immortalSage =>
          '古风谪仙男子云海雅韵 · 天青玉白水墨底 · 冰晶霜雪特效',
        TavernThemePreset.silverButler =>
          '金发翠瞳皇室温柔男神 · 象牙香槟微金浅底 · 星轨鎏金特效',
        TavernThemePreset.crimsonDuke =>
          '雨夜白发黑伞贵公子 · 暗夜绯红丝绒鎏金 · 绯红玫瑰花瓣特效',
        TavernThemePreset.goldenPrince =>
          '金发碧眼治愈系王子 · 暖阳微蓝珍珠浅底 · 曜金星芒特效',
        TavernThemePreset.velvetGambler =>
          '金发黑金扑克坏笑赌徒 · 冰雾珍珠翡翠微金 · 光羽星辉特效',
        TavernThemePreset.fallenSeraph =>
          '金环羽翼暗黑病娇神明 · 玄夜曜蓝霓虹玫红 · 飘落光羽特效',
        TavernThemePreset.rainRonin =>
          '雨夜斗笠银发红瞳浪客 · 冷月玄墨暗红破碎 · 雨夜斜飞银丝特效',
        TavernThemePreset.animeGlass =>
          '全屏星渊立绘 + 1080P 星空铁塔底衬 · 深紫毛玻璃 · 星轨极光',
        TavernThemePreset.azureArchive =>
          '清爽天青浅蓝底 · 1080P 海上樱花车站底衬 · 盛夏光斑特效',
        TavernThemePreset.cyberNeon =>
          '1080P 雨夜霓虹赛博少女壁纸 · 青粉电光描边 · 数据流光特效',
        TavernThemePreset.crimsonScroll =>
          '宣纸暖玉特化底纹 · 1080P 樱落花窗底衬 · 绯红花瓣特效',
        TavernThemePreset.midnight => '无背景插画干扰 · 纯粹护眼暗黑模式',
        TavernThemePreset.moonlitCathedral =>
          '1080P 月夜彩绘花窗与独酌少女 · 墨紫星穹琉璃 · 极光四芒星芒',
        TavernThemePreset.sakuraLattice =>
          '1080P 国风樱落花窗少女壁纸 · 浅粉琉璃高对比 · 立体樱吹雪',
        TavernThemePreset.azureCrossing =>
          '1080P 新海诚风夏日海边道口壁纸 · 清透海盐蓝白 · 盛夏微光流萤',
        TavernThemePreset.sunsetShore =>
          '1080P 油画感落霞海岸少女壁纸 · 琥珀鎏金暖暗 · 丁达尔余晖流萤',
        TavernThemePreset.auroraSnow =>
          '1080P 极光雪夜营火银发少女 · 深海冰蓝暗调 · 六瓣冰晶极光',
      };

  /// 对标 B站装扮编号铭牌
  String get serialCode => switch (this) {
        TavernThemePreset.starlightOracle => 'SO.099001',
        TavernThemePreset.astralNeko => 'AN.077001',
        TavernThemePreset.bilibiliSakura => 'CD.019001',
        TavernThemePreset.sweetMaid => 'SM.052013',
        TavernThemePreset.snowFox => 'SF.090818',
        TavernThemePreset.peachSprite => 'PS.061507',
        TavernThemePreset.immortalSage => 'ZX.000099',
        TavernThemePreset.silverButler => 'SB.052099',
        TavernThemePreset.crimsonDuke => 'CD.091314',
        TavernThemePreset.goldenPrince => 'GP.081520',
        TavernThemePreset.velvetGambler => 'VG.077777',
        TavernThemePreset.fallenSeraph => 'FS.066609',
        TavernThemePreset.rainRonin => 'RR.041920',
        TavernThemePreset.animeGlass => 'ST.000721',
        TavernThemePreset.azureArchive => 'BA.020415',
        TavernThemePreset.cyberNeon => 'CB.077209',
        TavernThemePreset.crimsonScroll => 'FY.008812',
        TavernThemePreset.midnight => 'MN.000001',
        TavernThemePreset.moonlitCathedral => 'ML.108001',
        TavernThemePreset.sakuraLattice => 'SL.108002',
        TavernThemePreset.azureCrossing => 'AC.108003',
        TavernThemePreset.sunsetShore => 'SS.108004',
        TavernThemePreset.auroraSnow => 'AS.108005',
      };

  String get badgeSeriesName => switch (this) {
        TavernThemePreset.starlightOracle => '星海神谕臻藏',
        TavernThemePreset.astralNeko => '星穹异瞳臻藏',
        TavernThemePreset.bilibiliSakura => '音律联觉限定',
        TavernThemePreset.sweetMaid => '甜莓女仆限定',
        TavernThemePreset.snowFox => '雪境灵狐典藏',
        TavernThemePreset.peachSprite => '盛夏蜜桃特辑',
        TavernThemePreset.immortalSage => '青莲谪仙雅集',
        TavernThemePreset.silverButler => '银曜执事典藏',
        TavernThemePreset.crimsonDuke => '绯夜公爵限定',
        TavernThemePreset.goldenPrince => '圣光王子特辑',
        TavernThemePreset.velvetGambler => '诡牌赌徒臻藏',
        TavernThemePreset.fallenSeraph => '堕羽圣徒典藏',
        TavernThemePreset.rainRonin => '雨夜浪客绘卷',
        TavernThemePreset.animeGlass => '星渊观测典藏',
        TavernThemePreset.azureArchive => '夏空学园纪念',
        TavernThemePreset.cyberNeon => '霓虹夜城特辑',
        TavernThemePreset.crimsonScroll => '浮世茶烟绘卷',
        TavernThemePreset.midnight => '静谧阅读基础',
        TavernThemePreset.moonlitCathedral => '月夜星穹臻藏',
        TavernThemePreset.sakuraLattice => '花窗璃光臻藏',
        TavernThemePreset.azureCrossing => '晴空海道臻藏',
        TavernThemePreset.sunsetShore => '落霞海岸臻藏',
        TavernThemePreset.auroraSnow => '极光冰原臻藏',
      };

  /// 装扮卡片横版主视觉头图（双端 MP4 主题自动选用真 2K 16:9 横版原生动态视频）
  String get bannerAsset => switch (this) {
        TavernThemePreset.starlightOracle =>
          '/official-media/starlight_oracle_wide_2k.mp4',
        TavernThemePreset.astralNeko =>
          'assets/wallpapers/astral_neko_wide_2k.jpg',
        TavernThemePreset.bilibiliSakura => 'assets/portraits/sakura_banner_hd.webp',
        TavernThemePreset.sweetMaid => 'assets/portraits/sweet_maid.jpg',
        TavernThemePreset.snowFox => 'assets/portraits/snow_fox.jpg',
        TavernThemePreset.peachSprite => 'assets/portraits/peach_sprite.jpg',
        TavernThemePreset.immortalSage => 'assets/portraits/immortal_sage.jpg',
        TavernThemePreset.silverButler => 'assets/portraits/silver_butler.jpg',
        TavernThemePreset.crimsonDuke => 'assets/portraits/crimson_duke.jpg',
        TavernThemePreset.goldenPrince => 'assets/portraits/golden_prince.jpg',
        TavernThemePreset.velvetGambler => 'assets/portraits/velvet_gambler.jpg',
        TavernThemePreset.fallenSeraph => 'assets/portraits/fallen_seraph.jpg',
        TavernThemePreset.rainRonin => 'assets/portraits/rain_ronin.png',
        TavernThemePreset.animeGlass => 'assets/portraits/seraphina.jpg',
        TavernThemePreset.azureArchive => 'assets/portraits/azure_banner.jpg',
        TavernThemePreset.cyberNeon => 'assets/wallpapers/cyber_neon.jpg',
        TavernThemePreset.crimsonScroll => 'assets/portraits/linwan.jpg',
        TavernThemePreset.midnight => 'assets/portraits/seraphina.jpg',
        TavernThemePreset.moonlitCathedral => 'assets/wallpapers/moonlit_tavern.jpg',
        TavernThemePreset.sakuraLattice => 'assets/wallpapers/sakura_window.jpg',
        TavernThemePreset.azureCrossing => 'assets/wallpapers/azure_crossing.jpg',
        TavernThemePreset.sunsetShore => 'assets/wallpapers/sunset_shore.jpg',
        TavernThemePreset.auroraSnow => 'assets/wallpapers/aurora_snow.jpg',
      };

  /// 全屏首页与登录页精细壁纸资产（手机竖屏默认走竖版动态 MP4，电脑宽屏通过 wallpaperAssetFor 走横版动态 MP4）
  String get wallpaperAsset => switch (this) {
        TavernThemePreset.starlightOracle =>
          '/official-media/starlight_oracle_portrait.mp4',
        TavernThemePreset.astralNeko =>
          '/official-media/astral_neko_portrait.mp4',
        TavernThemePreset.moonlitCathedral => 'assets/wallpapers/moonlit_tavern.jpg',
        TavernThemePreset.sakuraLattice => 'assets/wallpapers/sakura_window.jpg',
        TavernThemePreset.azureCrossing => 'assets/wallpapers/azure_crossing.jpg',
        TavernThemePreset.sunsetShore => 'assets/wallpapers/sunset_shore.jpg',
        TavernThemePreset.auroraSnow => 'assets/wallpapers/aurora_snow.jpg',
        TavernThemePreset.cyberNeon => 'assets/wallpapers/cyber_neon.jpg',
        TavernThemePreset.animeGlass => 'assets/wallpapers/starry_tower.jpg',
        TavernThemePreset.azureArchive => 'assets/wallpapers/sakura_station.jpg',
        TavernThemePreset.snowFox => 'assets/wallpapers/aurora_snow.jpg',
        TavernThemePreset.crimsonScroll => 'assets/wallpapers/sakura_window.jpg',
        TavernThemePreset.peachSprite => 'assets/wallpapers/sunset_shore.jpg',
        _ => bannerAsset,
      };

  /// 按当前屏幕比例智能选择最契合的壁纸资产（电脑宽屏用真 2K 16:9 横版大背景，手机竖屏用 9:16 原分辨率竖版 MP4）
  String wallpaperAssetFor({required bool isWide}) {
    if (this == TavernThemePreset.starlightOracle) {
      return isWide
          ? '/official-media/starlight_oracle_wide_2k.mp4'
          : '/official-media/starlight_oracle_portrait.mp4';
    }
    if (this == TavernThemePreset.astralNeko) {
      return isWide
          ? 'assets/wallpapers/astral_neko_wide_2k.jpg'
          : '/official-media/astral_neko_portrait.mp4';
    }
    return wallpaperAsset;
  }

  /// 左侧抽屉头图资产（竖向大展示区优先使用竖版动态立绘，避免裁切）
  String get drawerBannerAsset => switch (this) {
        TavernThemePreset.starlightOracle =>
          '/official-media/starlight_oracle_portrait.mp4',
        TavernThemePreset.astralNeko =>
          '/official-media/astral_neko_portrait.mp4',
        _ => bannerAsset,
      };

  /// 首页整屏壁纸对齐焦点（横版场景居中、人物立绘偏上防止切头）
  Alignment get wallpaperAlignment => switch (this) {
        TavernThemePreset.starlightOracle => const Alignment(0, -0.22),
        TavernThemePreset.astralNeko => const Alignment(0, -0.18),
        TavernThemePreset.moonlitCathedral ||
        TavernThemePreset.sakuraLattice ||
        TavernThemePreset.azureCrossing ||
        TavernThemePreset.sunsetShore ||
        TavernThemePreset.auroraSnow ||
        TavernThemePreset.cyberNeon ||
        TavernThemePreset.animeGlass ||
        TavernThemePreset.azureArchive ||
        TavernThemePreset.snowFox ||
        TavernThemePreset.crimsonScroll ||
        TavernThemePreset.peachSprite =>
          const Alignment(0, -0.12),
        _ => const Alignment(0, -0.45),
      };

  AvatarFrameStyle get frameStyle => switch (this) {
        TavernThemePreset.starlightOracle => AvatarFrameStyle.starlightOracle,
        TavernThemePreset.astralNeko => AvatarFrameStyle.astralPrism,
        TavernThemePreset.bilibiliSakura => AvatarFrameStyle.sakuraMusic,
        TavernThemePreset.sweetMaid => AvatarFrameStyle.sweetRibbon,
        TavernThemePreset.snowFox => AvatarFrameStyle.snowKitsune,
        TavernThemePreset.peachSprite => AvatarFrameStyle.peachBlossom,
        TavernThemePreset.immortalSage => AvatarFrameStyle.immortalJade,
        TavernThemePreset.silverButler => AvatarFrameStyle.royalGold,
        TavernThemePreset.crimsonDuke => AvatarFrameStyle.crimsonRose,
        TavernThemePreset.goldenPrince => AvatarFrameStyle.sunlitCrown,
        TavernThemePreset.velvetGambler => AvatarFrameStyle.emeraldSpade,
        TavernThemePreset.fallenSeraph => AvatarFrameStyle.fallenHalo,
        TavernThemePreset.rainRonin => AvatarFrameStyle.crimsonBlade,
        TavernThemePreset.animeGlass => AvatarFrameStyle.starlightGold,
        TavernThemePreset.azureArchive => AvatarFrameStyle.azureHalo,
        TavernThemePreset.cyberNeon => AvatarFrameStyle.cyberNeon,
        TavernThemePreset.crimsonScroll => AvatarFrameStyle.crimsonSeal,
        TavernThemePreset.midnight => AvatarFrameStyle.minimalist,
        TavernThemePreset.moonlitCathedral => AvatarFrameStyle.moonlitWindow,
        TavernThemePreset.sakuraLattice => AvatarFrameStyle.sakuraLattice,
        TavernThemePreset.azureCrossing => AvatarFrameStyle.azureHorizon,
        TavernThemePreset.sunsetShore => AvatarFrameStyle.sunsetGlow,
        TavernThemePreset.auroraSnow => AvatarFrameStyle.auroraCrystal,
      };
}

/// 颜色透明度兼容扩展
extension ColorAlphaCompat on Color {
  Color withOpacityCompat(double opacity) {
    final clamped = opacity.clamp(0.0, 1.0);
    return withAlpha((clamped * 255).round());
  }
}

/// 全局外观与操控偏好状态（支持自定义首页与聊天室背景，并本地持久化）
@immutable
class UiPreferences {
  const UiPreferences({
    this.preset = TavernThemePreset.bilibiliSakura,
    this.readingMode = ReadingMode.immersive,
    this.fontPreset = TavernFontPreset.systemDefault,
    this.fontSize = 15.5,
    this.lineHeight = 1.68,
    this.proseStyle = RpTextStyleConfig.defaultProse,
    this.dialogueStyle = RpTextStyleConfig.defaultDialogue,
    this.thoughtStyle = RpTextStyleConfig.defaultThought,
    this.backdropDim = 0.48,
    this.glassBlur = 15.0,
    this.chatStageOpacity = 0.22,
    this.bubbleStyle = ChatBubbleCustomization.defaultStyle,
    this.customHomeBackgroundUrl,
    this.customDrawerBannerUrl,
    this.customChatBackgroundUrl,
    this.chatBackgroundByCharacter = const {},
    this.groupBackgroundById = const {},
    this.backgroundMetaByKey = const {},
    this.appIconStyle = AppIconStyle.girl,
    this.effectLevel = AmbientEffectLevel.standard,
    this.portraitBreathing = true,
    this.cinematicRevealGeneration = true,
  });

  final TavernThemePreset preset;
  final ReadingMode readingMode;
  final TavernFontPreset fontPreset;
  final double fontSize;
  final double lineHeight;
  final RpTextStyleConfig proseStyle;
  final RpTextStyleConfig dialogueStyle;
  final RpTextStyleConfig thoughtStyle;
  final double backdropDim;
  final double glassBlur;
  /// 聊天主舞台底纱不透明度（0.0 = 完全透明零模糊，直看完整清晰立绘；1.0 = 护眼浓雾）
  final double chatStageOpacity;
  /// 可自定义的消息气泡样式（我的气泡与角色气泡完全独立可调）
  final ChatBubbleCustomization bubbleStyle;
  final String? customHomeBackgroundUrl;
  final String? customDrawerBannerUrl;
  final String? customChatBackgroundUrl;
  final Map<String, String> chatBackgroundByCharacter;
  final Map<String, String> groupBackgroundById;
  final Map<String, Map<String, dynamic>> backgroundMetaByKey;
  final AppIconStyle appIconStyle;
  final AmbientEffectLevel effectLevel;
  final bool portraitBreathing;
  /// 静谧赏画生成模式（默认开启）：生成回复期间隐去文字展现背景立绘，生成完毕后整段优雅浮现，彻底告别流式吐字乱跳
  final bool cinematicRevealGeneration;

  /// 解析某角色聊天室实际生效的自定义背景（角色专属 > 全局聊天背景 > null 回退立绘）
  String? resolveChatBackground(String characterId) {
    final perChar = chatBackgroundByCharacter[characterId]?.trim();
    if (perChar != null && perChar.isNotEmpty) return perChar;
    final globalChat = customChatBackgroundUrl?.trim();
    if (globalChat != null && globalChat.isNotEmpty) return globalChat;
    return null;
  }

  /// 解析某角色聊天室自定义背景关联的动态 / Live2D 元数据
  Map<String, dynamic>? resolveChatBackgroundMeta(String characterId) {
    final perChar = chatBackgroundByCharacter[characterId]?.trim();
    if (perChar != null && perChar.isNotEmpty) {
      return backgroundMetaByKey['char:$characterId'];
    }
    final globalChat = customChatBackgroundUrl?.trim();
    if (globalChat != null && globalChat.isNotEmpty) {
      return backgroundMetaByKey['chat'];
    }
    return null;
  }

  /// 解析某群聊房间实际生效的自定义背景（群聊专属 > 全局聊天背景 > null 回退默认场景）
  String? resolveGroupBackground(String groupId) {
    final perGroup = groupBackgroundById[groupId]?.trim();
    if (perGroup != null && perGroup.isNotEmpty) return perGroup;
    final globalChat = customChatBackgroundUrl?.trim();
    if (globalChat != null && globalChat.isNotEmpty) return globalChat;
    return null;
  }

  /// 解析某群聊房间自定义背景关联的动态 / Live2D 元数据
  Map<String, dynamic>? resolveGroupBackgroundMeta(String groupId) {
    final perGroup = groupBackgroundById[groupId]?.trim();
    if (perGroup != null && perGroup.isNotEmpty) {
      return backgroundMetaByKey['group:$groupId'];
    }
    final globalChat = customChatBackgroundUrl?.trim();
    if (globalChat != null && globalChat.isNotEmpty) {
      return backgroundMetaByKey['chat'];
    }
    return null;
  }

  bool get hasAnyCustomBackground =>
      (customHomeBackgroundUrl?.trim().isNotEmpty ?? false) ||
      (customDrawerBannerUrl?.trim().isNotEmpty ?? false) ||
      (customChatBackgroundUrl?.trim().isNotEmpty ?? false) ||
      chatBackgroundByCharacter.isNotEmpty ||
      groupBackgroundById.isNotEmpty;

  UiPreferences copyWith({
    TavernThemePreset? preset,
    ReadingMode? readingMode,
    TavernFontPreset? fontPreset,
    double? fontSize,
    double? lineHeight,
    RpTextStyleConfig? proseStyle,
    RpTextStyleConfig? dialogueStyle,
    RpTextStyleConfig? thoughtStyle,
    double? backdropDim,
    double? glassBlur,
    double? chatStageOpacity,
    ChatBubbleCustomization? bubbleStyle,
    String? customHomeBackgroundUrl,
    bool clearCustomHomeBackground = false,
    String? customDrawerBannerUrl,
    bool clearCustomDrawerBanner = false,
    String? customChatBackgroundUrl,
    bool clearCustomChatBackground = false,
    Map<String, String>? chatBackgroundByCharacter,
    Map<String, String>? groupBackgroundById,
    Map<String, Map<String, dynamic>>? backgroundMetaByKey,
    AppIconStyle? appIconStyle,
    AmbientEffectLevel? effectLevel,
    bool? portraitBreathing,
    bool? cinematicRevealGeneration,
  }) {
    return UiPreferences(
      preset: preset ?? this.preset,
      readingMode: readingMode ?? this.readingMode,
      fontPreset: fontPreset ?? this.fontPreset,
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      proseStyle: proseStyle ?? this.proseStyle,
      dialogueStyle: dialogueStyle ?? this.dialogueStyle,
      thoughtStyle: thoughtStyle ?? this.thoughtStyle,
      backdropDim: backdropDim ?? this.backdropDim,
      glassBlur: glassBlur ?? this.glassBlur,
      chatStageOpacity: chatStageOpacity ?? this.chatStageOpacity,
      bubbleStyle: bubbleStyle ?? this.bubbleStyle,
      customHomeBackgroundUrl: clearCustomHomeBackground
          ? null
          : (customHomeBackgroundUrl ?? this.customHomeBackgroundUrl),
      customDrawerBannerUrl: clearCustomDrawerBanner
          ? null
          : (customDrawerBannerUrl ?? this.customDrawerBannerUrl),
      customChatBackgroundUrl: clearCustomChatBackground
          ? null
          : (customChatBackgroundUrl ?? this.customChatBackgroundUrl),
      chatBackgroundByCharacter:
          chatBackgroundByCharacter ?? this.chatBackgroundByCharacter,
      groupBackgroundById: groupBackgroundById ?? this.groupBackgroundById,
      backgroundMetaByKey: backgroundMetaByKey ?? this.backgroundMetaByKey,
      appIconStyle: appIconStyle ?? this.appIconStyle,
      effectLevel: effectLevel ?? this.effectLevel,
      portraitBreathing: portraitBreathing ?? this.portraitBreathing,
      cinematicRevealGeneration:
          cinematicRevealGeneration ?? this.cinematicRevealGeneration,
    );
  }
}

class UiPreferencesNotifier extends Notifier<UiPreferences> {
  static const _kPresetKey = 'moyu_ui_preset';
  static const _kHomeBgKey = 'moyu_custom_home_bg';
  static const _kDrawerBannerKey = 'moyu_custom_drawer_banner';
  static const _kChatBgKey = 'moyu_custom_chat_bg';
  static const _kChatBgMapKey = 'moyu_custom_chat_bg_map';
  static const _kGroupBgMapKey = 'moyu_custom_group_bg_map';
  static const _kBgMetaMapKey = 'moyu_custom_bg_meta_map';
  static const _kBackdropDimKey = 'moyu_ui_backdrop_dim';
  static const _kGlassBlurKey = 'moyu_ui_glass_blur';
  static const _kChatStageOpacityKey = 'moyu_ui_chat_stage_opacity';
  static const _kBubbleStyleKey = 'moyu_ui_bubble_style_v1';
  static const _kEffectLevelKey = 'moyu_ui_effect_level';
  static const _kPortraitBreathingKey = 'moyu_ui_portrait_breathing';
  static const _kCinematicRevealKey = 'moyu_ui_cinematic_reveal';
  static const _kAppIconKey = 'moyu_app_icon_style';
  static const _kFontPresetKey = 'moyu_ui_font_preset';
  static const _kFontSizeKey = 'moyu_ui_font_size';
  static const _kReadingModeKey = 'moyu_ui_reading_mode';
  static const _kProseStyleKey = 'moyu_rp_prose_style';
  static const _kDialogueStyleKey = 'moyu_rp_dialogue_style';
  static const _kThoughtStyleKey = 'moyu_rp_thought_style';

  bool _hydrated = false;

  @override
  UiPreferences build() {
    if (!_hydrated) {
      _hydrated = true;
      Future.microtask(_hydrateFromStorage);
    }
    return const UiPreferences();
  }

  Future<void> _hydrateFromStorage() async {
    try {
      final sp = await SharedPreferences.getInstance();
      final presetName = sp.getString(_kPresetKey);
      TavernThemePreset? savedPreset;
      if (presetName != null && presetName.isNotEmpty) {
        for (final p in TavernThemePreset.values) {
          if (p.name == presetName) {
            savedPreset = p;
            break;
          }
        }
      }

      String? migrateBg(String? raw, String spKey) {
        final clean = raw?.trim();
        if (clean == null || clean.isEmpty) return null;
        if (clean == 'assets/portraits/sakura_banner.jpg' ||
            clean == 'assets/portraits/sakura_banner.webp' ||
            clean == 'assets/portraits/sakura_banner_hd.jpg') {
          const upgraded = 'assets/portraits/sakura_banner_hd.webp';
          sp.setString(spKey, upgraded);
          return upgraded;
        }
        if (clean == '/official-media/starlight_oracle_wide.mp4' ||
            clean.endsWith('/official-media/starlight_oracle_wide.mp4')) {
          const upgraded = '/official-media/starlight_oracle_wide_2k.mp4';
          sp.setString(spKey, upgraded);
          return upgraded;
        }
        return clean;
      }

      final homeBg = migrateBg(sp.getString(_kHomeBgKey), _kHomeBgKey);
      final drawerBg =
          migrateBg(sp.getString(_kDrawerBannerKey), _kDrawerBannerKey);
      final chatBg = migrateBg(sp.getString(_kChatBgKey), _kChatBgKey);
      final savedDim = sp.getDouble(_kBackdropDimKey);
      final savedBlur = sp.getDouble(_kGlassBlurKey);
      final savedStageOpacity = sp.getDouble(_kChatStageOpacityKey);
      final savedBubbleRaw = sp.getString(_kBubbleStyleKey);
      ChatBubbleCustomization? savedBubbleStyle;
      if (savedBubbleRaw != null && savedBubbleRaw.isNotEmpty) {
        try {
          savedBubbleStyle =
              ChatBubbleCustomization.fromJson(jsonDecode(savedBubbleRaw));
        } catch (_) {}
      }
      final savedEffectName = sp.getString(_kEffectLevelKey);
      AmbientEffectLevel? savedEffect;
      if (savedEffectName != null && savedEffectName.isNotEmpty) {
        for (final lv in AmbientEffectLevel.values) {
          if (lv.name == savedEffectName) {
            savedEffect = lv;
            break;
          }
        }
      }
      final savedBreathing = sp.getBool(_kPortraitBreathingKey);
      final savedCinematicReveal = sp.getBool(_kCinematicRevealKey);
      final savedFontPreset =
          TavernFontPresetMeta.fromStorageKey(sp.getString(_kFontPresetKey));
      final savedFontSize = sp.getDouble(_kFontSizeKey);
      final savedReadingModeName = sp.getString(_kReadingModeKey);
      ReadingMode? savedReadingMode;
      if (savedReadingModeName != null && savedReadingModeName.isNotEmpty) {
        for (final rm in ReadingMode.values) {
          if (rm.name == savedReadingModeName) {
            savedReadingMode = rm;
            break;
          }
        }
      }
      final savedIconName = sp.getString(_kAppIconKey);
      AppIconStyle? savedIcon;
      if (savedIconName != null && savedIconName.isNotEmpty) {
        for (final style in AppIconStyle.values) {
          if (style.name == savedIconName) {
            savedIcon = style;
            break;
          }
        }
      }

      final mapRaw = sp.getString(_kChatBgMapKey);
      final parsedMap = <String, String>{};
      var mapMigrated = false;
      if (mapRaw != null && mapRaw.isNotEmpty) {
        final decoded = jsonDecode(mapRaw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final k = entry.key.toString().trim();
            var v = entry.value.toString().trim();
            if (v == 'assets/portraits/sakura_banner.jpg' ||
                v == 'assets/portraits/sakura_banner.webp' ||
                v == 'assets/portraits/sakura_banner_hd.jpg') {
              v = 'assets/portraits/sakura_banner_hd.webp';
              mapMigrated = true;
            }
            if (k.isNotEmpty && v.isNotEmpty) {
              parsedMap[k] = v;
            }
          }
        }
      }
      if (mapMigrated) {
        await sp.setString(_kChatBgMapKey, jsonEncode(parsedMap));
      }

      final groupMapRaw = sp.getString(_kGroupBgMapKey);
      final parsedGroupMap = <String, String>{};
      if (groupMapRaw != null && groupMapRaw.isNotEmpty) {
        final decoded = jsonDecode(groupMapRaw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final k = entry.key.toString().trim();
            final v = entry.value.toString().trim();
            if (k.isNotEmpty && v.isNotEmpty) {
              parsedGroupMap[k] = v;
            }
          }
        }
      }

      final metaRaw = sp.getString(_kBgMetaMapKey);
      final parsedMeta = <String, Map<String, dynamic>>{};
      if (metaRaw != null && metaRaw.isNotEmpty) {
        final decoded = jsonDecode(metaRaw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final k = entry.key.toString().trim();
            if (k.isNotEmpty && entry.value is Map) {
              parsedMeta[k] = Map<String, dynamic>.from(entry.value as Map);
            }
          }
        }
      }

      final savedProseRaw = sp.getString(_kProseStyleKey);
      final savedDialogueRaw = sp.getString(_kDialogueStyleKey);
      final savedThoughtRaw = sp.getString(_kThoughtStyleKey);

      RpTextStyleConfig parseRpStyle(
        String? raw,
        RpTextStyleConfig fallback,
      ) {
        if (raw == null || raw.isEmpty) return fallback;
        try {
          return RpTextStyleConfig.fromJson(
            jsonDecode(raw),
            fallback: fallback,
          );
        } catch (_) {
          return fallback;
        }
      }

      final clampedFontSize = savedFontSize?.clamp(12.0, 24.0);
      final savedProseStyle = savedProseRaw != null && savedProseRaw.isNotEmpty
          ? parseRpStyle(savedProseRaw, RpTextStyleConfig.defaultProse)
          : (clampedFontSize != null
              ? RpTextStyleConfig.defaultProse
                  .copyWith(fontSize: clampedFontSize)
              : state.proseStyle);
      final savedDialogueStyle =
          parseRpStyle(savedDialogueRaw, RpTextStyleConfig.defaultDialogue);
      final savedThoughtStyle =
          parseRpStyle(savedThoughtRaw, RpTextStyleConfig.defaultThought);

      state = state.copyWith(
        preset: savedPreset ?? state.preset,
        readingMode: savedReadingMode ?? state.readingMode,
        fontPreset: savedFontPreset,
        fontSize: clampedFontSize ?? savedProseStyle.fontSize,
        proseStyle: savedProseStyle,
        dialogueStyle: savedDialogueStyle,
        thoughtStyle: savedThoughtStyle,
        backdropDim: savedDim?.clamp(0.0, 0.85) ?? state.backdropDim,
        glassBlur: savedBlur?.clamp(0.0, 28.0) ?? state.glassBlur,
        chatStageOpacity:
            savedStageOpacity?.clamp(0.0, 1.0) ?? state.chatStageOpacity,
        bubbleStyle: savedBubbleStyle ?? state.bubbleStyle,
        effectLevel: savedEffect ?? state.effectLevel,
        portraitBreathing: savedBreathing ?? state.portraitBreathing,
        cinematicRevealGeneration:
            savedCinematicReveal ?? state.cinematicRevealGeneration,
        customHomeBackgroundUrl: (homeBg != null && homeBg.isNotEmpty)
            ? homeBg
            : null,
        clearCustomHomeBackground: homeBg == null || homeBg.isEmpty,
        customDrawerBannerUrl: (drawerBg != null && drawerBg.isNotEmpty)
            ? drawerBg
            : null,
        clearCustomDrawerBanner: drawerBg == null || drawerBg.isEmpty,
        customChatBackgroundUrl: (chatBg != null && chatBg.isNotEmpty)
            ? chatBg
            : null,
        clearCustomChatBackground: chatBg == null || chatBg.isEmpty,
        chatBackgroundByCharacter:
            parsedMap.isNotEmpty ? parsedMap : state.chatBackgroundByCharacter,
        groupBackgroundById:
            parsedGroupMap.isNotEmpty ? parsedGroupMap : state.groupBackgroundById,
        backgroundMetaByKey:
            parsedMeta.isNotEmpty ? parsedMeta : state.backgroundMetaByKey,
        appIconStyle: savedIcon ?? state.appIconStyle,
      );
      if (savedIcon != null && savedIcon != AppIconStyle.girl) {
        applyAppIcon(savedIcon.name, savedIcon.webFaviconUrl);
      }
      final fontsToPreload = <TavernFontPreset>{
        savedFontPreset,
        if (savedProseStyle.fontPreset != null) savedProseStyle.fontPreset!,
        if (savedDialogueStyle.fontPreset != null)
          savedDialogueStyle.fontPreset!,
        if (savedThoughtStyle.fontPreset != null) savedThoughtStyle.fontPreset!,
      };
      for (final f in fontsToPreload) {
        if (f.isCloudFont) {
          ensureTavernFontLoaded(f);
        }
      }
    } catch (_) {
      // 测试环境或受限 Web 环境下静默降级为内存态
    }
  }

  Future<void> _persistString(String key, String? value) async {
    try {
      final sp = await SharedPreferences.getInstance();
      if (value == null || value.trim().isEmpty) {
        await sp.remove(key);
      } else {
        await sp.setString(key, value.trim());
      }
    } catch (_) {}
  }

  Future<void> _persistDouble(String key, double value) async {
    try {
      final sp = await SharedPreferences.getInstance();
      await sp.setDouble(key, value);
    } catch (_) {}
  }

  void setPreset(TavernThemePreset preset) {
    state = state.copyWith(preset: preset);
    _persistString(_kPresetKey, preset.name);
  }

  void setAppIconStyle(AppIconStyle style) {
    state = state.copyWith(appIconStyle: style);
    _persistString(_kAppIconKey, style.name);
    applyAppIcon(style.name, style.webFaviconUrl);
  }

  /// 根据账号性别自动应用专属默认主题与 APP 图标
  /// - force=true（注册/主动切性别）：立即切换为对应默认主题与图标
  /// - force=false（登录/恢复会话）：仅当本地未手动保存过偏好时自动套用
  Future<void> applyGenderDefaults(
    String gender, {
    bool force = false,
  }) async {
    final g = gender.trim().toLowerCase();
    if (g != 'female' && g != 'male') return;

    final targetPreset = g == 'female'
        ? TavernThemePreset.silverButler
        : TavernThemePreset.bilibiliSakura;
    final targetIcon =
        g == 'female' ? AppIconStyle.blondePrince : AppIconStyle.girl;

    if (force) {
      setPreset(targetPreset);
      setAppIconStyle(targetIcon);
      return;
    }

    try {
      final sp = await SharedPreferences.getInstance();
      final hasPreset = (sp.getString(_kPresetKey) ?? '').isNotEmpty;
      final hasIcon = (sp.getString(_kAppIconKey) ?? '').isNotEmpty;
      if (!hasPreset) {
        setPreset(targetPreset);
      }
      if (!hasIcon) {
        setAppIconStyle(targetIcon);
      }
    } catch (_) {
      setPreset(targetPreset);
      setAppIconStyle(targetIcon);
    }
  }

  void setReadingMode(ReadingMode mode) {
    state = state.copyWith(readingMode: mode);
    _persistString(_kReadingModeKey, mode.name);
  }

  void setFontPreset(TavernFontPreset fontPreset) {
    state = state.copyWith(fontPreset: fontPreset);
    _persistString(_kFontPresetKey, fontPreset.name);
    if (fontPreset.isCloudFont) {
      ensureTavernFontLoaded(fontPreset);
    }
  }

  void setFontSize(double size) {
    final clamped = size.clamp(12.0, 24.0);
    final updatedProse = state.proseStyle.copyWith(fontSize: clamped);
    state = state.copyWith(
      fontSize: clamped,
      proseStyle: updatedProse,
    );
    _persistDouble(_kFontSizeKey, clamped);
    _persistString(_kProseStyleKey, jsonEncode(updatedProse.toJson()));
  }

  void setProseStyle(RpTextStyleConfig style) {
    state = state.copyWith(
      proseStyle: style,
      fontSize: style.fontSize,
    );
    _persistString(_kProseStyleKey, jsonEncode(style.toJson()));
    _persistDouble(_kFontSizeKey, style.fontSize);
    if (style.fontPreset != null && style.fontPreset!.isCloudFont) {
      ensureTavernFontLoaded(style.fontPreset!);
    }
  }

  void setDialogueStyle(RpTextStyleConfig style) {
    state = state.copyWith(dialogueStyle: style);
    _persistString(_kDialogueStyleKey, jsonEncode(style.toJson()));
    if (style.fontPreset != null && style.fontPreset!.isCloudFont) {
      ensureTavernFontLoaded(style.fontPreset!);
    }
  }

  void setThoughtStyle(RpTextStyleConfig style) {
    state = state.copyWith(thoughtStyle: style);
    _persistString(_kThoughtStyleKey, jsonEncode(style.toJson()));
    if (style.fontPreset != null && style.fontPreset!.isCloudFont) {
      ensureTavernFontLoaded(style.fontPreset!);
    }
  }

  void setRpStyleForRole(RpTextRole role, RpTextStyleConfig style) {
    switch (role) {
      case RpTextRole.prose:
        setProseStyle(style);
      case RpTextRole.dialogue:
        setDialogueStyle(style);
      case RpTextRole.thought:
        setThoughtStyle(style);
    }
  }

  void resetRpTextStyles() {
    state = state.copyWith(
      fontSize: RpTextStyleConfig.defaultProse.fontSize,
      proseStyle: RpTextStyleConfig.defaultProse,
      dialogueStyle: RpTextStyleConfig.defaultDialogue,
      thoughtStyle: RpTextStyleConfig.defaultThought,
    );
    _persistDouble(_kFontSizeKey, RpTextStyleConfig.defaultProse.fontSize);
    _persistString(_kProseStyleKey, null);
    _persistString(_kDialogueStyleKey, null);
    _persistString(_kThoughtStyleKey, null);
  }

  void setBackdropDim(double dim) {
    final clamped = dim.clamp(0.0, 0.85);
    state = state.copyWith(backdropDim: clamped);
    _persistDouble(_kBackdropDimKey, clamped);
  }

  void setGlassBlur(double blur) {
    final clamped = blur.clamp(0.0, 28.0);
    state = state.copyWith(glassBlur: clamped);
    _persistDouble(_kGlassBlurKey, clamped);
  }

  void setChatStageOpacity(double opacity) {
    final clamped = opacity.clamp(0.0, 1.0);
    state = state.copyWith(chatStageOpacity: clamped);
    _persistDouble(_kChatStageOpacityKey, clamped);
  }

  void setBubbleStyle(ChatBubbleCustomization style) {
    state = state.copyWith(bubbleStyle: style);
    _persistString(_kBubbleStyleKey, jsonEncode(style.toJson()));
  }

  void applyBubblePreset(
    ChatBubbleStylePreset preset, {
    bool applyBackdropHints = false,
  }) {
    final nextBubble = ChatBubbleCustomization.fromPreset(preset);
    final nextStage = applyBackdropHints && preset.recommendedStageOpacity != null
        ? preset.recommendedStageOpacity!.clamp(0.0, 1.0)
        : state.chatStageOpacity;
    final nextDim = applyBackdropHints && preset.recommendedBackdropDim != null
        ? preset.recommendedBackdropDim!.clamp(0.0, 0.85)
        : state.backdropDim;
    state = state.copyWith(
      bubbleStyle: nextBubble,
      chatStageOpacity: nextStage,
      backdropDim: nextDim,
    );
    _persistString(_kBubbleStyleKey, jsonEncode(nextBubble.toJson()));
    if (applyBackdropHints && preset.recommendedStageOpacity != null) {
      _persistDouble(_kChatStageOpacityKey, nextStage);
    }
    if (applyBackdropHints && preset.recommendedBackdropDim != null) {
      _persistDouble(_kBackdropDimKey, nextDim);
    }
  }

  void setUserBubbleStyle(ChatBubbleSideStyle style) {
    setBubbleStyle(
      state.bubbleStyle.copyWith(
        presetId: 'custom',
        userBubble: style,
      ),
    );
  }

  void setAiBubbleStyle(ChatBubbleSideStyle style) {
    setBubbleStyle(
      state.bubbleStyle.copyWith(
        presetId: 'custom',
        aiBubble: style,
      ),
    );
  }

  /// 一键纯透赏立绘模式：背景压暗归 0%、聊天中枢舞台底纱归 0%、零模糊，完整清晰直看背后立绘
  void applyPureTransparentStageMode() {
    state = state.copyWith(
      backdropDim: 0.0,
      chatStageOpacity: 0.0,
    );
    _persistDouble(_kBackdropDimKey, 0.0);
    _persistDouble(_kChatStageOpacityKey, 0.0);
  }

  void resetBubbleAndStageStyle() {
    state = state.copyWith(
      bubbleStyle: ChatBubbleCustomization.defaultStyle,
      chatStageOpacity: 0.22,
      backdropDim: 0.48,
      glassBlur: 15.0,
    );
    _persistString(_kBubbleStyleKey, null);
    _persistDouble(_kChatStageOpacityKey, 0.22);
    _persistDouble(_kBackdropDimKey, 0.48);
    _persistDouble(_kGlassBlurKey, 15.0);
  }

  void setEffectLevel(AmbientEffectLevel level) {
    state = state.copyWith(effectLevel: level);
    _persistString(_kEffectLevelKey, level.name);
  }

  void setPortraitBreathing(bool enabled) {
    state = state.copyWith(portraitBreathing: enabled);
    SharedPreferences.getInstance()
        .then((sp) => sp.setBool(_kPortraitBreathingKey, enabled))
        .catchError((_) => false);
  }

  void setCinematicRevealGeneration(bool enabled) {
    state = state.copyWith(cinematicRevealGeneration: enabled);
    SharedPreferences.getInstance()
        .then((sp) => sp.setBool(_kCinematicRevealKey, enabled))
        .catchError((_) => false);
  }

  Map<String, Map<String, dynamic>> _nextMetaMap(
    String key,
    Map<String, dynamic>? meta, {
    required bool remove,
  }) {
    final next = Map<String, Map<String, dynamic>>.from(
      state.backgroundMetaByKey,
    );
    if (remove || meta == null || meta.isEmpty) {
      next.remove(key);
    } else {
      next[key] = Map<String, dynamic>.from(meta);
    }
    _persistString(_kBgMetaMapKey, next.isEmpty ? null : jsonEncode(next));
    return next;
  }

  void setCustomHomeBackground(String? url, {Map<String, dynamic>? meta}) {
    final clean = url?.trim() ?? '';
    if (clean.isEmpty) {
      state = state.copyWith(
        clearCustomHomeBackground: true,
        backgroundMetaByKey: _nextMetaMap('home', null, remove: true),
      );
      _persistString(_kHomeBgKey, null);
    } else {
      state = state.copyWith(
        customHomeBackgroundUrl: clean,
        backgroundMetaByKey: _nextMetaMap('home', meta, remove: meta == null),
      );
      _persistString(_kHomeBgKey, clean);
    }
  }

  void setCustomDrawerBanner(String? url, {Map<String, dynamic>? meta}) {
    final clean = url?.trim() ?? '';
    if (clean.isEmpty) {
      state = state.copyWith(
        clearCustomDrawerBanner: true,
        backgroundMetaByKey: _nextMetaMap('drawer', null, remove: true),
      );
      _persistString(_kDrawerBannerKey, null);
    } else {
      state = state.copyWith(
        customDrawerBannerUrl: clean,
        backgroundMetaByKey: _nextMetaMap('drawer', meta, remove: meta == null),
      );
      _persistString(_kDrawerBannerKey, clean);
    }
  }

  void setCustomChatBackground(String? url, {Map<String, dynamic>? meta}) {
    final clean = url?.trim() ?? '';
    if (clean.isEmpty) {
      state = state.copyWith(
        clearCustomChatBackground: true,
        backgroundMetaByKey: _nextMetaMap('chat', null, remove: true),
      );
      _persistString(_kChatBgKey, null);
    } else {
      state = state.copyWith(
        customChatBackgroundUrl: clean,
        backgroundMetaByKey: _nextMetaMap('chat', meta, remove: meta == null),
      );
      _persistString(_kChatBgKey, clean);
    }
  }

  void setCharacterChatBackground(
    String characterId,
    String? url, {
    Map<String, dynamic>? meta,
  }) {
    final next = Map<String, String>.from(state.chatBackgroundByCharacter);
    final clean = url?.trim() ?? '';
    if (clean.isEmpty) {
      next.remove(characterId);
    } else {
      next[characterId] = clean;
    }
    final nextMeta = _nextMetaMap(
      'char:$characterId',
      meta,
      remove: clean.isEmpty || meta == null,
    );
    state = state.copyWith(
      chatBackgroundByCharacter: next,
      backgroundMetaByKey: nextMeta,
    );
    _persistString(_kChatBgMapKey, next.isEmpty ? null : jsonEncode(next));
  }

  void setGroupChatBackground(
    String groupId,
    String? url, {
    Map<String, dynamic>? meta,
  }) {
    final next = Map<String, String>.from(state.groupBackgroundById);
    final clean = url?.trim() ?? '';
    if (clean.isEmpty) {
      next.remove(groupId);
    } else {
      next[groupId] = clean;
    }
    final nextMeta = _nextMetaMap(
      'group:$groupId',
      meta,
      remove: clean.isEmpty || meta == null,
    );
    state = state.copyWith(
      groupBackgroundById: next,
      backgroundMetaByKey: nextMeta,
    );
    _persistString(_kGroupBgMapKey, next.isEmpty ? null : jsonEncode(next));
  }

  void clearAllCustomBackgrounds() {
    state = state.copyWith(
      clearCustomHomeBackground: true,
      clearCustomDrawerBanner: true,
      clearCustomChatBackground: true,
      chatBackgroundByCharacter: const {},
      groupBackgroundById: const {},
      backgroundMetaByKey: const {},
    );
    _persistString(_kHomeBgKey, null);
    _persistString(_kDrawerBannerKey, null);
    _persistString(_kChatBgKey, null);
    _persistString(_kChatBgMapKey, null);
    _persistString(_kGroupBgMapKey, null);
    _persistString(_kBgMetaMapKey, null);
  }
}

final uiPreferencesProvider =
    NotifierProvider<UiPreferencesNotifier, UiPreferences>(
  UiPreferencesNotifier.new,
);

/// 全方位二次元特化设计令牌（Design Tokens）
@immutable
class TavernThemeTokens extends ThemeExtension<TavernThemeTokens> {
  const TavernThemeTokens({
    required this.scaffoldBg,
    required this.surfaceGlass,
    required this.surfaceElevated,
    required this.glassBorder,
    required this.primaryText,
    required this.secondaryText,
    required this.narrationText,
    required this.dialogueAccent,
    required this.userBubbleBg,
    required this.aiBubbleBg,
    required this.accent,
    required this.secondaryAccent,
    required this.homePatternColors,
    required this.usePortraitBackdrop,
    required this.hasHomeHeroBanner,
    required this.isDark,
  });

  final Color scaffoldBg;
  final Color surfaceGlass;
  final Color surfaceElevated;
  final Color glassBorder;
  final Color primaryText;
  final Color secondaryText;
  final Color narrationText;
  final Color dialogueAccent;
  final Color userBubbleBg;
  final Color aiBubbleBg;
  final Color accent;
  final Color secondaryAccent;
  final List<Color> homePatternColors;
  final bool usePortraitBackdrop;
  final bool hasHomeHeroBanner;
  final bool isDark;

  /// 1. 音律炫彩 · 樱粉潮流（高级香槟淡粉：偏白珠光底色掺一点点暖香槟金）
  static const bilibiliSakura = TavernThemeTokens(
    scaffoldBg: Color(0xFFFDF7F4),
    surfaceGlass: Color(0xEBFFFBF8),
    surfaceElevated: Color(0xFFFFF8F5),
    glassBorder: Color(0x4DE5B8A8),
    primaryText: Color(0xFF2B1F23),
    secondaryText: Color(0xFF836A6E),
    narrationText: Color(0xFF5C474B),
    dialogueAccent: Color(0xFFD45279),
    userBubbleBg: Color(0xFFEC7A9C),
    aiBubbleBg: Color(0xF5FFFAF7),
    accent: Color(0xFFE86F96),
    secondaryAccent: Color(0xFFE9C4A7),
    homePatternColors: [Color(0xFFFDF3EE), Color(0xFFFCF7F4), Color(0xFFF9EFE8)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1b. 甜莓女仆 · 草莓执事（高级奶霜微金白 + 轻奢莓粉）
  static const sweetMaid = TavernThemeTokens(
    scaffoldBg: Color(0xFFFCF6F5),
    surfaceGlass: Color(0xEBFFFBF9),
    surfaceElevated: Color(0xFFFFF7F5),
    glassBorder: Color(0x4DE8BCB4),
    primaryText: Color(0xFF2B1C20),
    secondaryText: Color(0xFF82666C),
    narrationText: Color(0xFF5D464B),
    dialogueAccent: Color(0xFFD6456E),
    userBubbleBg: Color(0xFFE65C82),
    aiBubbleBg: Color(0xF5FFFAF8),
    accent: Color(0xFFE65C82),
    secondaryAccent: Color(0xFFEBC8A6),
    homePatternColors: [Color(0xFFFDF0ED), Color(0xFFFCF6F5), Color(0xFFFAF2E8)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1c. 霜雪狐娘 · 幻紫雪境（高级月光银白 + 淡雪紫）
  static const snowFox = TavernThemeTokens(
    scaffoldBg: Color(0xFFF8F7FC),
    surfaceGlass: Color(0xEBFCFBFF),
    surfaceElevated: Color(0xFFFAF8FE),
    glassBorder: Color(0x4DCAC0E6),
    primaryText: Color(0xFF211C33),
    secondaryText: Color(0xFF6B6485),
    narrationText: Color(0xFF4C4666),
    dialogueAccent: Color(0xFF6B4EE6),
    userBubbleBg: Color(0xFF8368EC),
    aiBubbleBg: Color(0xF5FBF9FF),
    accent: Color(0xFF8368EC),
    secondaryAccent: Color(0xFFD8D0E8),
    homePatternColors: [Color(0xFFF2EEFA), Color(0xFFF8F7FC), Color(0xFFF2F6FA)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1d. 蜜桃精灵 · 盛夏软萌（高级白桃香槟金白）
  static const peachSprite = TavernThemeTokens(
    scaffoldBg: Color(0xFFFDF8F3),
    surfaceGlass: Color(0xEBFFFCF8),
    surfaceElevated: Color(0xFFFFF9F4),
    glassBorder: Color(0x4DEBC4A8),
    primaryText: Color(0xFF2D211B),
    secondaryText: Color(0xFF846B5D),
    narrationText: Color(0xFF604B40),
    dialogueAccent: Color(0xFFD95B38),
    userBubbleBg: Color(0xFFF07B56),
    aiBubbleBg: Color(0xF5FFFAF5),
    accent: Color(0xFFF07B56),
    secondaryAccent: Color(0xFFECC896),
    homePatternColors: [Color(0xFFFDF1E8), Color(0xFFFDF8F3), Color(0xFFFAF3E6)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1e. 青莲谪仙 · 水墨清霜（高级天青瓷白 + 素金玉韵）
  static const immortalSage = TavernThemeTokens(
    scaffoldBg: Color(0xFFF5F9F8),
    surfaceGlass: Color(0xEBF9FCFB),
    surfaceElevated: Color(0xFFF7FBFA),
    glassBorder: Color(0x4DAFCFC9),
    primaryText: Color(0xFF182828),
    secondaryText: Color(0xFF5A7371),
    narrationText: Color(0xFF3E5755),
    dialogueAccent: Color(0xFF137A72),
    userBubbleBg: Color(0xFF1E8E84),
    aiBubbleBg: Color(0xF5F8FCFB),
    accent: Color(0xFF1E8E84),
    secondaryAccent: Color(0xFFC8D7C8),
    homePatternColors: [Color(0xFFEBF4F2), Color(0xFFF5F9F8), Color(0xFFF5F6F0)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1f. 银曜执事 · 鎏金花房（女性向男神：象牙香槟暖白 + 皇室琥珀鎏金）
  static const silverButler = TavernThemeTokens(
    scaffoldBg: Color(0xFFFDFBF6),
    surfaceGlass: Color(0xEBFFFDFA),
    surfaceElevated: Color(0xFFFFFCF7),
    glassBorder: Color(0x52DFC692),
    primaryText: Color(0xFF282118),
    secondaryText: Color(0xFF7D6E59),
    narrationText: Color(0xFF5A4E3F),
    dialogueAccent: Color(0xFFB37B24),
    userBubbleBg: Color(0xFFC89236),
    aiBubbleBg: Color(0xF5FFFDF8),
    accent: Color(0xFFC89236),
    secondaryAccent: Color(0xFF66B38C),
    homePatternColors: [Color(0xFFFAF3E3), Color(0xFFFDFBF6), Color(0xFFF2F7F0)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1g. 绯夜公爵 · 玫瑰月夜（女性向男神：哥特暗夜深蓝黑 + 绯红玫瑰鎏金）
  static const crimsonDuke = TavernThemeTokens(
    scaffoldBg: Color(0xFF100B12),
    surfaceGlass: Color(0x881C1220),
    surfaceElevated: Color(0xF0221627),
    glassBorder: Color(0x4DD95A7A),
    primaryText: Color(0xFFF9F1F4),
    secondaryText: Color(0xFFC6B2BC),
    narrationText: Color(0xFFD8C6CE),
    dialogueAccent: Color(0xFFF2C97D),
    userBubbleBg: Color(0xCC9F2343),
    aiBubbleBg: Color(0xA61D1322),
    accent: Color(0xFFD93B63),
    secondaryAccent: Color(0xFFE8BE6E),
    homePatternColors: [Color(0xFF261224), Color(0xFF141122), Color(0xFF100B12)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 1h. 圣光王子 · 曜金彩窗（女性向男神：珍珠暖阳浅底 + 曜金微蓝）
  static const goldenPrince = TavernThemeTokens(
    scaffoldBg: Color(0xFFF7FAFD),
    surfaceGlass: Color(0xEBFCFDFE),
    surfaceElevated: Color(0xFFFAFCFF),
    glassBorder: Color(0x52D8C18A),
    primaryText: Color(0xFF1D2433),
    secondaryText: Color(0xFF627089),
    narrationText: Color(0xFF47556E),
    dialogueAccent: Color(0xFF2568B8),
    userBubbleBg: Color(0xFF347CD1),
    aiBubbleBg: Color(0xF5FAFCFF),
    accent: Color(0xFFD69A32),
    secondaryAccent: Color(0xFF347CD1),
    homePatternColors: [Color(0xFFEDF4FC), Color(0xFFFDF8EE), Color(0xFFF7FAFD)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1i. 诡牌赌徒 · 翡翠筹码（女性向男神：轻奢冰雾珍珠白 + 孔雀翡翠金）
  static const velvetGambler = TavernThemeTokens(
    scaffoldBg: Color(0xFFF4F9F8),
    surfaceGlass: Color(0xEBFAFDFC),
    surfaceElevated: Color(0xFFF7FCFA),
    glassBorder: Color(0x5299D3C3),
    primaryText: Color(0xFF162426),
    secondaryText: Color(0xFF557173),
    narrationText: Color(0xFF3A5558),
    dialogueAccent: Color(0xFF0E8A74),
    userBubbleBg: Color(0xFF129880),
    aiBubbleBg: Color(0xF5F8FCFB),
    accent: Color(0xFF129880),
    secondaryAccent: Color(0xFFD9A441),
    homePatternColors: [Color(0xFFE7F5F1), Color(0xFFF9F6EC), Color(0xFFF4F9F8)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 1j. 堕羽圣徒 · 绯色神明（女性向男神：玄夜曜蓝 + 霓虹绯玫 + 圣金光环）
  static const fallenSeraph = TavernThemeTokens(
    scaffoldBg: Color(0xFF0B0A13),
    surfaceGlass: Color(0x8A171327),
    surfaceElevated: Color(0xF01C1730),
    glassBorder: Color(0x52F43F8E),
    primaryText: Color(0xFFF7F2FA),
    secondaryText: Color(0xFFB5A9C9),
    narrationText: Color(0xFFD0C5E2),
    dialogueAccent: Color(0xFFF8D07A),
    userBubbleBg: Color(0xCCE11D74),
    aiBubbleBg: Color(0xA6151226),
    accent: Color(0xFFF43F8E),
    secondaryAccent: Color(0xFF5B8DEF),
    homePatternColors: [Color(0xFF1D1234), Color(0xFF0E1530), Color(0xFF0B0A13)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 1k. 雨夜浪客 · 霜刃红瞳（女性向男神：冷月玄墨 + 霜银微红破碎美学）
  static const rainRonin = TavernThemeTokens(
    scaffoldBg: Color(0xFF0E1015),
    surfaceGlass: Color(0x88181B24),
    surfaceElevated: Color(0xF01D212D),
    glassBorder: Color(0x4DE06C75),
    primaryText: Color(0xFFF3F4F8),
    secondaryText: Color(0xFFA6AEBF),
    narrationText: Color(0xFFC5CCD9),
    dialogueAccent: Color(0xFFF28B94),
    userBubbleBg: Color(0xCCB83B4B),
    aiBubbleBg: Color(0xA6171A23),
    accent: Color(0xFFE05263),
    secondaryAccent: Color(0xFF9FB6D4),
    homePatternColors: [Color(0xFF1A1E2B), Color(0xFF1A1318), Color(0xFF0E1015)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 2. 星穹幻想 · 立绘毛玻璃（深邃星夜紫）
  static const animeGlass = TavernThemeTokens(
    scaffoldBg: Color(0xFF0E101A),
    surfaceGlass: Color(0x7A161A2B),
    surfaceElevated: Color(0xEB1C2136),
    glassBorder: Color(0x3DFFFFFF),
    primaryText: Color(0xFFF4F5FA),
    secondaryText: Color(0xFFB5BCD4),
    narrationText: Color(0xFFC3CAE0),
    dialogueAccent: Color(0xFFFFD8A8),
    userBubbleBg: Color(0xCC7C69EF),
    aiBubbleBg: Color(0x96171B2C),
    accent: Color(0xFF9D8CFF),
    secondaryAccent: Color(0xFFFBBF24),
    homePatternColors: [Color(0xFF1F163D), Color(0xFF121526), Color(0xFF0E101A)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 3. 碧蓝夏空 · 清新海盐（高级晴空银白 + 微金海盐蓝）
  static const azureArchive = TavernThemeTokens(
    scaffoldBg: Color(0xFFF5F9FD),
    surfaceGlass: Color(0xEBFAFCFF),
    surfaceElevated: Color(0xFFF7FAFE),
    glassBorder: Color(0x4DB2D2EC),
    primaryText: Color(0xFF182838),
    secondaryText: Color(0xFF5D748B),
    narrationText: Color(0xFF455D75),
    dialogueAccent: Color(0xFF1373C7),
    userBubbleBg: Color(0xFF2B99EB),
    aiBubbleBg: Color(0xF5F8FBFF),
    accent: Color(0xFF2B99EB),
    secondaryAccent: Color(0xFFBFDDF0),
    homePatternColors: [Color(0xFFEBF4FC), Color(0xFFF5F9FD), Color(0xFFF6F7F4)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 4. 霓虹电音 · 赛博夜城（高对比青粉电音暗黑二次元风）
  static const cyberNeon = TavernThemeTokens(
    scaffoldBg: Color(0xFF090D16),
    surfaceGlass: Color(0x94111827),
    surfaceElevated: Color(0xF0131B2E),
    glassBorder: Color(0x5200F0FF),
    primaryText: Color(0xFFF0F9FF),
    secondaryText: Color(0xFF94A3B8),
    narrationText: Color(0xFFCBD5E1),
    dialogueAccent: Color(0xFF22D3EE),
    userBubbleBg: Color(0xFFE11D74),
    aiBubbleBg: Color(0x9E0F172A),
    accent: Color(0xFFFF2E93),
    secondaryAccent: Color(0xFF00F0FF),
    homePatternColors: [Color(0xFF1E1035), Color(0xFF0B192C), Color(0xFF090D16)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 5. 绯月古卷 · 浮世茶烟（高级洒金宣纸暖玉白）
  static const crimsonScroll = TavernThemeTokens(
    scaffoldBg: Color(0xFFFAF6F1),
    surfaceGlass: Color(0xEBFCF9F5),
    surfaceElevated: Color(0xFFFDF9F4),
    glassBorder: Color(0x4DDCC3A6),
    primaryText: Color(0xFF2C221E),
    secondaryText: Color(0xFF816F64),
    narrationText: Color(0xFF5D4C42),
    dialogueAccent: Color(0xFFB53B3B),
    userBubbleBg: Color(0xFFCB4A4A),
    aiBubbleBg: Color(0xF5FDF9F4),
    accent: Color(0xFFCB4A4A),
    secondaryAccent: Color(0xFFDDC088),
    homePatternColors: [Color(0xFFF5ECE3), Color(0xFFFAF6F1), Color(0xFFF6F0E4)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 6. 极简深空暗夜（无背景画，纯享护眼）
  static const midnight = TavernThemeTokens(
    scaffoldBg: Color(0xFF0B0D12),
    surfaceGlass: Color(0xE6141720),
    surfaceElevated: Color(0xFF1B1F2B),
    glassBorder: Color(0x1FFFFFFF),
    primaryText: Color(0xFFECEEF5),
    secondaryText: Color(0xFF8F96AB),
    narrationText: Color(0xFFA7AEC2),
    dialogueAccent: Color(0xFF9CC8FF),
    userBubbleBg: Color(0xFF3A4D8F),
    aiBubbleBg: Color(0xFF151923),
    accent: Color(0xFF7AA2F7),
    secondaryAccent: Color(0xFF9ECE6A),
    homePatternColors: [Color(0xFF0B0D12), Color(0xFF0B0D12), Color(0xFF0B0D12)],
    usePortraitBackdrop: false,
    hasHomeHeroBanner: false,
    isDark: true,
  );

  /// 7. 月夜彩窗 · 墨紫星穹（1080P 全景暗色旗舰）
  static const moonlitCathedral = TavernThemeTokens(
    scaffoldBg: Color(0xFF0D0E1B),
    surfaceGlass: Color(0x8A171930),
    surfaceElevated: Color(0xF01C1F38),
    glassBorder: Color(0x52B48CFF),
    primaryText: Color(0xFFF6F5FF),
    secondaryText: Color(0xFFB7B9D9),
    narrationText: Color(0xFFD0D2EC),
    dialogueAccent: Color(0xFFA5E6FF),
    userBubbleBg: Color(0xCC8A63F2),
    aiBubbleBg: Color(0xA6161930),
    accent: Color(0xFFB48CFF),
    secondaryAccent: Color(0xFFFB7299),
    homePatternColors: [Color(0xFF1B153A), Color(0xFF11142B), Color(0xFF0D0E1B)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 8. 樱落花窗 · 国风璃光（1080P 清新樱粉亮色）
  static const sakuraLattice = TavernThemeTokens(
    scaffoldBg: Color(0xFFFFF5F8),
    surfaceGlass: Color(0xEBFFFBFD),
    surfaceElevated: Color(0xFFFFF9FB),
    glassBorder: Color(0x52E88BA8),
    primaryText: Color(0xFF2B1C28),
    secondaryText: Color(0xFF73596B),
    narrationText: Color(0xFF523D4C),
    dialogueAccent: Color(0xFFD64576),
    userBubbleBg: Color(0xFFE85583),
    aiBubbleBg: Color(0xF5FFF9FC),
    accent: Color(0xFFE85583),
    secondaryAccent: Color(0xFFFFA5BE),
    homePatternColors: [Color(0xFFFFEBF1), Color(0xFFFFF5F8), Color(0xFFF9F1F6)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 9. 晴空海道 · 盛夏蓝湾（1080P 新海诚风通透亮色）
  static const azureCrossing = TavernThemeTokens(
    scaffoldBg: Color(0xFFF0F8FF),
    surfaceGlass: Color(0xEBF8FCFF),
    surfaceElevated: Color(0xFFF7FBFF),
    glassBorder: Color(0x5269B6EB),
    primaryText: Color(0xFF13283E),
    secondaryText: Color(0xFF4D6A85),
    narrationText: Color(0xFF35506B),
    dialogueAccent: Color(0xFF1272CB),
    userBubbleBg: Color(0xFF1E87E6),
    aiBubbleBg: Color(0xF5F7FBFF),
    accent: Color(0xFF1E87E6),
    secondaryAccent: Color(0xFF5AD2F4),
    homePatternColors: [Color(0xFFE3F2FF), Color(0xFFF0F8FF), Color(0xFFF3FAFF)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: false,
  );

  /// 10. 暮色余晖 · 落霞海岸（1080P 油画黄昏暖暗）
  static const sunsetShore = TavernThemeTokens(
    scaffoldBg: Color(0xFF141120),
    surfaceGlass: Color(0x8C211B33),
    surfaceElevated: Color(0xF0251E38),
    glassBorder: Color(0x52FF9A66),
    primaryText: Color(0xFFFFF6F0),
    secondaryText: Color(0xFFCBB9CA),
    narrationText: Color(0xFFE2D2DF),
    dialogueAccent: Color(0xFFFFD885),
    userBubbleBg: Color(0xCCEA6C4D),
    aiBubbleBg: Color(0xA6201A32),
    accent: Color(0xFFFF8A5B),
    secondaryAccent: Color(0xFFF7C968),
    homePatternColors: [Color(0xFF351D36), Color(0xFF1F1630), Color(0xFF141120)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 11. 极光雪夜 · 冰原营火（1080P 深海极光暗色）
  static const auroraSnow = TavernThemeTokens(
    scaffoldBg: Color(0xFF0A1220),
    surfaceGlass: Color(0x8A122036),
    surfaceElevated: Color(0xF015243C),
    glassBorder: Color(0x524CE8C8),
    primaryText: Color(0xFFF1FAFF),
    secondaryText: Color(0xFFA2BDD4),
    narrationText: Color(0xFFC5DBEC),
    dialogueAccent: Color(0xFF7CF5DC),
    userBubbleBg: Color(0xCC2193B0),
    aiBubbleBg: Color(0xA6111F35),
    accent: Color(0xFF47E3C2),
    secondaryAccent: Color(0xFF60B2FF),
    homePatternColors: [Color(0xFF0F2940), Color(0xFF0E1D34), Color(0xFF0A1220)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 12. 星海圣咏 · 晶蝶神谕（粉金星穹紫晶暗色旗舰动态 MP4）
  static const starlightOracle = TavernThemeTokens(
    scaffoldBg: Color(0xFF140E1D),
    surfaceGlass: Color(0x8C231834),
    surfaceElevated: Color(0xF2271B3B),
    glassBorder: Color(0x5CF4A2CB),
    primaryText: Color(0xFFFFF7FB),
    secondaryText: Color(0xFFD5BED8),
    narrationText: Color(0xFFEBD9EE),
    dialogueAccent: Color(0xFFFFDBA6),
    userBubbleBg: Color(0xCCDF6C9F),
    aiBubbleBg: Color(0xAA221734),
    accent: Color(0xFFF48FB1),
    secondaryAccent: Color(0xFFF5D08A),
    homePatternColors: [Color(0xFF341D40), Color(0xFF21132E), Color(0xFF140E1D)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  /// 13. 星穹幻喵 · 异瞳星魅（男生旗舰：星渊午夜蓝黑 + 电光紫蓝 + 异瞳琥珀曜金）
  static const astralNeko = TavernThemeTokens(
    scaffoldBg: Color(0xFF070914),
    surfaceGlass: Color(0x88101630),
    surfaceElevated: Color(0xF0131B3A),
    glassBorder: Color(0x5C7B8CFF),
    primaryText: Color(0xFFF5F7FF),
    secondaryText: Color(0xFFB5C3EB),
    narrationText: Color(0xFFD4DEFA),
    dialogueAccent: Color(0xFFFFD166),
    userBubbleBg: Color(0xCC6D4AFF),
    aiBubbleBg: Color(0xA60E142D),
    accent: Color(0xFF8B6CFF),
    secondaryAccent: Color(0xFFFFC857),
    homePatternColors: [Color(0xFF191D52), Color(0xFF1C103D), Color(0xFF070914)],
    usePortraitBackdrop: true,
    hasHomeHeroBanner: true,
    isDark: true,
  );

  @override
  TavernThemeTokens copyWith({
    Color? scaffoldBg,
    Color? surfaceGlass,
    Color? surfaceElevated,
    Color? glassBorder,
    Color? primaryText,
    Color? secondaryText,
    Color? narrationText,
    Color? dialogueAccent,
    Color? userBubbleBg,
    Color? aiBubbleBg,
    Color? accent,
    Color? secondaryAccent,
    List<Color>? homePatternColors,
    bool? usePortraitBackdrop,
    bool? hasHomeHeroBanner,
    bool? isDark,
  }) {
    return TavernThemeTokens(
      scaffoldBg: scaffoldBg ?? this.scaffoldBg,
      surfaceGlass: surfaceGlass ?? this.surfaceGlass,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      glassBorder: glassBorder ?? this.glassBorder,
      primaryText: primaryText ?? this.primaryText,
      secondaryText: secondaryText ?? this.secondaryText,
      narrationText: narrationText ?? this.narrationText,
      dialogueAccent: dialogueAccent ?? this.dialogueAccent,
      userBubbleBg: userBubbleBg ?? this.userBubbleBg,
      aiBubbleBg: aiBubbleBg ?? this.aiBubbleBg,
      accent: accent ?? this.accent,
      secondaryAccent: secondaryAccent ?? this.secondaryAccent,
      homePatternColors: homePatternColors ?? this.homePatternColors,
      usePortraitBackdrop: usePortraitBackdrop ?? this.usePortraitBackdrop,
      hasHomeHeroBanner: hasHomeHeroBanner ?? this.hasHomeHeroBanner,
      isDark: isDark ?? this.isDark,
    );
  }

  @override
  TavernThemeTokens lerp(ThemeExtension<TavernThemeTokens>? other, double t) {
    if (other is! TavernThemeTokens) return this;
    return TavernThemeTokens(
      scaffoldBg: Color.lerp(scaffoldBg, other.scaffoldBg, t) ?? scaffoldBg,
      surfaceGlass:
          Color.lerp(surfaceGlass, other.surfaceGlass, t) ?? surfaceGlass,
      surfaceElevated:
          Color.lerp(surfaceElevated, other.surfaceElevated, t) ??
              surfaceElevated,
      glassBorder:
          Color.lerp(glassBorder, other.glassBorder, t) ?? glassBorder,
      primaryText:
          Color.lerp(primaryText, other.primaryText, t) ?? primaryText,
      secondaryText:
          Color.lerp(secondaryText, other.secondaryText, t) ?? secondaryText,
      narrationText:
          Color.lerp(narrationText, other.narrationText, t) ?? narrationText,
      dialogueAccent:
          Color.lerp(dialogueAccent, other.dialogueAccent, t) ?? dialogueAccent,
      userBubbleBg:
          Color.lerp(userBubbleBg, other.userBubbleBg, t) ?? userBubbleBg,
      aiBubbleBg: Color.lerp(aiBubbleBg, other.aiBubbleBg, t) ?? aiBubbleBg,
      accent: Color.lerp(accent, other.accent, t) ?? accent,
      secondaryAccent:
          Color.lerp(secondaryAccent, other.secondaryAccent, t) ??
              secondaryAccent,
      homePatternColors:
          t < 0.5 ? homePatternColors : other.homePatternColors,
      usePortraitBackdrop:
          t < 0.5 ? usePortraitBackdrop : other.usePortraitBackdrop,
      hasHomeHeroBanner: t < 0.5 ? hasHomeHeroBanner : other.hasHomeHeroBanner,
      isDark: t < 0.5 ? isDark : other.isDark,
    );
  }
}

TavernThemeTokens tokensForPreset(TavernThemePreset preset) {
  return switch (preset) {
    TavernThemePreset.starlightOracle => TavernThemeTokens.starlightOracle,
    TavernThemePreset.astralNeko => TavernThemeTokens.astralNeko,
    TavernThemePreset.bilibiliSakura => TavernThemeTokens.bilibiliSakura,
    TavernThemePreset.sweetMaid => TavernThemeTokens.sweetMaid,
    TavernThemePreset.snowFox => TavernThemeTokens.snowFox,
    TavernThemePreset.peachSprite => TavernThemeTokens.peachSprite,
    TavernThemePreset.immortalSage => TavernThemeTokens.immortalSage,
    TavernThemePreset.silverButler => TavernThemeTokens.silverButler,
    TavernThemePreset.crimsonDuke => TavernThemeTokens.crimsonDuke,
    TavernThemePreset.goldenPrince => TavernThemeTokens.goldenPrince,
    TavernThemePreset.velvetGambler => TavernThemeTokens.velvetGambler,
    TavernThemePreset.fallenSeraph => TavernThemeTokens.fallenSeraph,
    TavernThemePreset.rainRonin => TavernThemeTokens.rainRonin,
    TavernThemePreset.animeGlass => TavernThemeTokens.animeGlass,
    TavernThemePreset.azureArchive => TavernThemeTokens.azureArchive,
    TavernThemePreset.cyberNeon => TavernThemeTokens.cyberNeon,
    TavernThemePreset.crimsonScroll => TavernThemeTokens.crimsonScroll,
    TavernThemePreset.midnight => TavernThemeTokens.midnight,
    TavernThemePreset.moonlitCathedral => TavernThemeTokens.moonlitCathedral,
    TavernThemePreset.sakuraLattice => TavernThemeTokens.sakuraLattice,
    TavernThemePreset.azureCrossing => TavernThemeTokens.azureCrossing,
    TavernThemePreset.sunsetShore => TavernThemeTokens.sunsetShore,
    TavernThemePreset.auroraSnow => TavernThemeTokens.auroraSnow,
  };
}

/// Windows 桌面端高定中英混排字体栈：
/// - 英文与数字优先使用 Win11 原生现代无衬线字体 Segoe UI Variable
/// - 简体中文自动无缝回退至 Windows 原生 UI 高清字体 Microsoft YaHei UI，行高居中更精准、告别生硬伪粗体
const String kWindowsPrimaryFontFamily = 'Segoe UI Variable';
const List<String> kWindowsFontFamilyFallback = <String>[
  'Microsoft YaHei UI',
  'Segoe UI',
  'PingFang SC',
  'Noto Sans SC',
  'sans-serif',
];

TextTheme _buildDesktopRefinedTextTheme(
  TextTheme base,
  TavernThemeTokens tokens, {
  required String? primaryFamily,
  required List<String> fallbackFamilies,
  required bool refineWeightsForWindows,
}) {
  TextStyle? tune(
    TextStyle? s, {
    FontWeight? weight,
    double? height,
    double? letterSpacing,
  }) {
    if (s == null) return null;
    return s.copyWith(
      fontFamily: primaryFamily,
      fontFamilyFallback: fallbackFamilies,
      fontWeight: refineWeightsForWindows ? (weight ?? s.fontWeight) : s.fontWeight,
      height: refineWeightsForWindows ? (height ?? s.height) : s.height,
      letterSpacing:
          refineWeightsForWindows ? (letterSpacing ?? s.letterSpacing) : s.letterSpacing,
    );
  }

  return base.copyWith(
    displayLarge: tune(base.displayLarge, weight: FontWeight.w700, height: 1.25),
    displayMedium:
        tune(base.displayMedium, weight: FontWeight.w700, height: 1.28),
    headlineLarge:
        tune(base.headlineLarge, weight: FontWeight.w700, height: 1.3),
    headlineMedium:
        tune(base.headlineMedium, weight: FontWeight.w700, height: 1.32),
    headlineSmall:
        tune(base.headlineSmall, weight: FontWeight.w700, height: 1.32),
    titleLarge: tune(
      base.titleLarge,
      weight: FontWeight.w700,
      height: 1.34,
      letterSpacing: 0.15,
    ),
    titleMedium: tune(
      base.titleMedium,
      weight: FontWeight.w600,
      height: 1.36,
      letterSpacing: 0.15,
    ),
    titleSmall: tune(
      base.titleSmall,
      weight: FontWeight.w600,
      height: 1.36,
      letterSpacing: 0.1,
    ),
    bodyLarge: tune(
      base.bodyLarge,
      weight: FontWeight.w400,
      height: 1.45,
      letterSpacing: 0.12,
    ),
    bodyMedium: tune(
      base.bodyMedium,
      weight: FontWeight.w400,
      height: 1.42,
      letterSpacing: 0.1,
    ),
    bodySmall: tune(
      base.bodySmall,
      weight: FontWeight.w400,
      height: 1.38,
      letterSpacing: 0.08,
    ),
    labelLarge: tune(
      base.labelLarge,
      weight: FontWeight.w600,
      height: 1.28,
      letterSpacing: 0.15,
    ),
    labelMedium: tune(
      base.labelMedium,
      weight: FontWeight.w600,
      height: 1.25,
      letterSpacing: 0.12,
    ),
    labelSmall: tune(
      base.labelSmall,
      weight: FontWeight.w500,
      height: 1.24,
      letterSpacing: 0.1,
    ),
  );
}

ThemeData buildTavernTheme(
  TavernThemePreset preset, {
  TavernFontPreset fontPreset = TavernFontPreset.systemDefault,
}) {
  final tokens = tokensForPreset(preset);
  final brightness = tokens.isDark ? Brightness.dark : Brightness.light;
  final isWindowsDesktop =
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
  final primaryFamily = fontPreset.resolvePrimaryFamily();
  final fallbackFamilies = fontPreset.resolveFallbackFamilies();
  final applyCustomTextTheme =
      isWindowsDesktop || fontPreset != TavernFontPreset.systemDefault;

  final colorScheme = ColorScheme.fromSeed(
    seedColor: tokens.accent,
    brightness: brightness,
  );
  final baseTheme = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: colorScheme,
    fontFamily: primaryFamily,
    fontFamilyFallback: applyCustomTextTheme ? fallbackFamilies : null,
  );

  return baseTheme.copyWith(
    scaffoldBackgroundColor: tokens.scaffoldBg,
    splashFactory: InkSparkle.splashFactory,
    textTheme: applyCustomTextTheme
        ? _buildDesktopRefinedTextTheme(
            baseTheme.textTheme,
            tokens,
            primaryFamily: primaryFamily,
            fallbackFamilies: fallbackFamilies,
            refineWeightsForWindows: isWindowsDesktop,
          )
        : baseTheme.textTheme,
    primaryTextTheme: applyCustomTextTheme
        ? _buildDesktopRefinedTextTheme(
            baseTheme.primaryTextTheme,
            tokens,
            primaryFamily: primaryFamily,
            fallbackFamilies: fallbackFamilies,
            refineWeightsForWindows: isWindowsDesktop,
          )
        : baseTheme.primaryTextTheme,
    appBarTheme: AppBarTheme(
      backgroundColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      foregroundColor: tokens.primaryText,
      titleTextStyle: TextStyle(
        fontFamily: primaryFamily,
        fontFamilyFallback: applyCustomTextTheme ? fallbackFamilies : null,
        fontSize: 16.5,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.15,
        color: tokens.primaryText,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      elevation: 6,
      closeIconColor: Colors.white70,
      backgroundColor: tokens.isDark
          ? const Color(0xF01C1E2E)
          : const Color(0xF028202E),
      contentTextStyle: TextStyle(
        fontFamily: primaryFamily,
        fontFamilyFallback: applyCustomTextTheme ? fallbackFamilies : null,
        fontSize: 12.8,
        fontWeight: FontWeight.w500,
        color: Colors.white,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: tokens.accent.withOpacityCompat(tokens.isDark ? 0.35 : 0.28),
          width: 0.9,
        ),
      ),
      insetPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
    ),
    tooltipTheme: TooltipThemeData(
      waitDuration: const Duration(milliseconds: 420),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      textStyle: TextStyle(
        fontFamily: primaryFamily,
        fontFamilyFallback: applyCustomTextTheme ? fallbackFamilies : null,
        fontSize: 12,
        fontWeight: FontWeight.w500,
        color: tokens.isDark ? Colors.white : const Color(0xFFFDFDFF),
        height: 1.3,
      ),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          tokens.accent.withOpacityCompat(0.10),
          tokens.isDark ? const Color(0xF0181A28) : const Color(0xEC241E2B),
        ),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: tokens.accent.withOpacityCompat(0.32),
          width: 0.85,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(0.26),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      radius: const Radius.circular(999),
      thickness: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.hovered) ||
            states.contains(WidgetState.dragged)) {
          return 7.0;
        }
        return 4.5;
      }),
      thumbColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.dragged)) {
          return tokens.accent.withOpacityCompat(0.68);
        }
        if (states.contains(WidgetState.hovered)) {
          return tokens.accent.withOpacityCompat(0.45);
        }
        return tokens.secondaryText.withOpacityCompat(
          tokens.isDark ? 0.28 : 0.24,
        );
      }),
      trackVisibility: const WidgetStatePropertyAll(false),
    ),
    dividerTheme: DividerThemeData(
      color: tokens.glassBorder.withOpacityCompat(tokens.isDark ? 0.65 : 0.72),
      thickness: 0.8,
      space: 1,
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: tokens.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: tokens.surfaceElevated,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: tokens.glassBorder.withOpacityCompat(tokens.isDark ? 0.85 : 0.75),
        ),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: Color.alphaBlend(
        tokens.accent.withOpacityCompat(tokens.isDark ? 0.08 : 0.04),
        tokens.surfaceElevated,
      ).withOpacityCompat(tokens.isDark ? 0.94 : 0.97),
      surfaceTintColor: Colors.transparent,
      elevation: 14,
      shadowColor: Colors.black.withOpacityCompat(tokens.isDark ? 0.50 : 0.14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: tokens.glassBorder.withOpacityCompat(tokens.isDark ? 0.92 : 0.85),
          width: 1.0,
        ),
      ),
      textStyle: TextStyle(
        fontFamily: primaryFamily,
        fontFamilyFallback: applyCustomTextTheme ? fallbackFamilies : null,
        fontSize: 13.5,
        fontWeight: FontWeight.w500,
        color: tokens.primaryText,
      ),
      labelTextStyle: WidgetStatePropertyAll(
        TextStyle(
          fontFamily: primaryFamily,
          fontFamilyFallback: applyCustomTextTheme ? fallbackFamilies : null,
          fontSize: 13.5,
          fontWeight: FontWeight.w500,
          color: tokens.primaryText,
        ),
      ),
      iconColor: tokens.accent,
    ),
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: {
        TargetPlatform.android: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.iOS: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.macOS: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.windows: FadeUpwardsPageTransitionsBuilder(),
        TargetPlatform.linux: FadeUpwardsPageTransitionsBuilder(),
      },
    ),
    extensions: <ThemeExtension<dynamic>>[tokens],
  );
}

extension TavernThemeContext on BuildContext {
  TavernThemeTokens get tavernTokens =>
      Theme.of(this).extension<TavernThemeTokens>() ??
      TavernThemeTokens.bilibiliSakura;
}

/// 通用毛玻璃容器组件（内置透明 Material 画布确保水波纹清晰呈现）
/// 当 `enableBlur` 为 false 或底色近乎不透明（alpha >= 0.94）时自动跳过昂贵的 BackdropFilter 离屏模糊，显著提升移动端滚动帧率
class GlassSurface extends StatelessWidget {
  const GlassSurface({
    super.key,
    required this.child,
    this.blur = 16.0,
    this.enableBlur = true,
    this.borderRadius = const BorderRadius.all(Radius.circular(18)),
    this.padding,
    this.color,
    this.borderColor,
    this.boxShadow,
  });

  final Widget child;
  final double blur;
  final bool enableBlur;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry? padding;
  final Color? color;
  final Color? borderColor;
  final List<BoxShadow>? boxShadow;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final mobileWeb = isMobileWebViewport(context);
    final isWinDesktop =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
    final rawColor = color ?? tokens.surfaceGlass;
    // Windows 桌面端温和收敛离屏高斯模糊半径并跳过高不透明度容器模糊，
    // 显著降低多层玻璃叠加在动态背景上的 GPU 帧拷贝耗时，同时保持高定通透观感
    final effectiveSigma = isWinDesktop
        ? blur.clamp(0.0, 8.0)
        : blur.clamp(0.0, 16.0);
    final alphaCutoff = isWinDesktop ? 0.82 : 0.94;
    // 手机网页端（尤其微信 XWeb / iOS Safari CanvasKit）跳过高耗离屏 BackdropFilter 模糊 FBO，
    // 自动适度提升半透明琉璃浓度并保留顶部高光渐变，消除显存峰值崩溃；桌面网页端与原生 App 保持满血真毛玻璃
    final shouldBlur = !mobileWeb &&
        enableBlur &&
        effectiveSigma > 0.5 &&
        rawColor.a < alphaCutoff;
    final effectiveColor = (mobileWeb && enableBlur && rawColor.a < 0.90)
        ? rawColor.withOpacityCompat((rawColor.a + 0.12).clamp(0.0, 0.93))
        : rawColor;

    final resolvedBorderColor = borderColor ??
        (isWinDesktop
            ? (tokens.isDark
                ? Colors.white.withOpacityCompat(0.11)
                : Colors.white.withOpacityCompat(0.72))
            : tokens.glassBorder);
    final materialChild = Material(
      type: MaterialType.transparency,
      child: child,
    );

    Widget buildBox(Color fillColor, Widget content) {
      return Container(
        padding: padding,
        decoration: BoxDecoration(
          color: fillColor,
          gradient: color == null || isWinDesktop
              ? LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    Color.lerp(
                      fillColor,
                      Colors.white,
                      tokens.isDark ? 0.045 : 0.24,
                    )!,
                    fillColor,
                  ],
                )
              : null,
          borderRadius: borderRadius,
          border: Border.all(
            color: resolvedBorderColor,
            width: isWinDesktop ? 0.75 : 0.95,
          ),
          boxShadow: boxShadow,
        ),
        child: content,
      );
    }

    // 手机网页端（尤其微信 XWeb / iOS Safari CanvasKit）始终跳过 BackdropFilter，
    // 彻底避免离屏 FBO 峰值内存开销。
    if (mobileWeb) {
      return ClipRRect(
        borderRadius: borderRadius,
        child: buildBox(effectiveColor, materialChild),
      );
    }

    if (isWinDesktop) {
      // Windows 桌面端始终保持固定节点拓扑（无论 enableBlur / blur / 透明度 / 缩放如何动态切换，
      // 均只切换 BackdropFilter.enabled，绝不替换父节点，防止摧毁下方聊天输入焦点、草稿或表单子树）。
      return RepaintBoundary(
        child: ValueListenableBuilder<bool>(
          valueListenable: desktopResizingNotifier,
          child: materialChild,
          builder: (context, isResizing, staticChild) {
            final activeBlur = shouldBlur && !isResizing;
            final fill = (shouldBlur && isResizing)
                ? effectiveColor.withOpacityCompat(
                    (effectiveColor.a + 0.09).clamp(0.0, 0.92),
                  )
                : effectiveColor;
            return ClipRRect(
              borderRadius: borderRadius,
              child: BackdropFilter(
                enabled: activeBlur,
                filter: ImageFilter.blur(
                  sigmaX: activeBlur ? effectiveSigma : 0.0,
                  sigmaY: activeBlur ? effectiveSigma : 0.0,
                ),
                child: buildBox(fill, staticChild!),
              ),
            );
          },
        ),
      );
    }

    // 桌面网页端 / 原生移动端同样保持固定 BackdropFilter 节点拓扑，
    // 切换静谧赏画 0% 透明态或拖动毛玻璃滑块时仅开关 enabled，绝不卸载重挂载子状态树。
    return RepaintBoundary(
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          enabled: shouldBlur,
          filter: ImageFilter.blur(
            sigmaX: shouldBlur ? effectiveSigma : 0.0,
            sigmaY: shouldBlur ? effectiveSigma : 0.0,
          ),
          child: buildBox(effectiveColor, materialChild),
        ),
      ),
    );
  }
}

/// 轻量无侵入按压微缩放反馈容器（基于 Listener，不抢占滚动/点击/长按手势）
class TavernPressScale extends StatefulWidget {
  const TavernPressScale({
    super.key,
    required this.child,
    this.pressedScale = 0.978,
    this.enabled = true,
  });

  final Widget child;
  final double pressedScale;
  final bool enabled;

  @override
  State<TavernPressScale> createState() => _TavernPressScaleState();
}

class _TavernPressScaleState extends State<TavernPressScale> {
  bool _pressed = false;

  void _setPressed(bool next) {
    if (!widget.enabled || _pressed == next || !mounted) return;
    setState(() => _pressed = next);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed ? widget.pressedScale : 1.0,
        duration: Duration(milliseconds: _pressed ? 85 : 165),
        curve: _pressed ? Curves.easeOut : Curves.easeOutCubic,
        child: widget.child,
      ),
    );
  }
}

/// 全站统一的单行紧凑圆角筛选胶囊（用于酒馆书架、世界书库与装扮中心）
class TavernFilterPill extends StatelessWidget {
  const TavernFilterPill({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
    this.accent,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Color? accent;

  @override
  Widget build(BuildContext context) {
    final tokens = context.tavernTokens;
    final activeAccent = accent ?? tokens.accent;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: TavernPressScale(
        pressedScale: 0.95,
        child: GestureDetector(
          onTap: () {
            HapticFeedback.selectionClick();
            onTap();
          },
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
            constraints: const BoxConstraints(minHeight: 30),
            padding: const EdgeInsets.symmetric(horizontal: 12.5, vertical: 5),
            decoration: BoxDecoration(
              color: selected ? activeAccent : tokens.surfaceGlass,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: selected ? activeAccent : tokens.glassBorder,
                width: 0.9,
              ),
              boxShadow: selected
                  ? [
                      BoxShadow(
                        color: activeAccent.withOpacityCompat(0.24),
                        blurRadius: 8,
                        offset: const Offset(0, 2),
                      ),
                    ]
                  : null,
            ),
            alignment: Alignment.center,
            child: Text(
              label,
              maxLines: 1,
              softWrap: false,
              style: TextStyle(
                fontSize: 12,
                height: 1.15,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? Colors.white : tokens.primaryText,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// B站装扮同款：粉丝专属装扮编号铭牌组件（如 CD.019001）
class GarbSerialBadge extends StatelessWidget {
  const GarbSerialBadge({
    super.key,
    required this.preset,
    this.compact = false,
    this.mini = false,
  });

  final TavernThemePreset preset;
  final bool compact;
  final bool mini;

  @override
  Widget build(BuildContext context) {
    final tokens = tokensForPreset(preset);
    final startColor = Color.lerp(tokens.accent, Colors.black, 0.14)!;
    final endColor = Color.lerp(
      Color.lerp(tokens.accent, tokens.secondaryAccent, 0.42)!,
      Colors.black,
      0.22,
    )!;
    const textShadow = [
      Shadow(
        blurRadius: 4,
        color: Color(0x88000000),
        offset: Offset(0, 1),
      ),
    ];
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: mini ? 8 : (compact ? 9 : 10),
        vertical: mini ? 2.8 : (compact ? 3 : 4),
      ),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [
            startColor.withOpacityCompat(0.95),
            endColor.withOpacityCompat(0.94),
          ],
        ),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: Colors.white.withOpacityCompat(0.45),
          width: 0.85,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacityCompat(0.18),
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.auto_awesome_rounded,
            size: mini ? 9.5 : 11,
            color: Colors.white,
          ),
          SizedBox(width: mini ? 3 : 4),
          if (!compact) ...[
            Text(
              preset.badgeSeriesName,
              style: TextStyle(
                fontSize: mini ? 9.2 : 10,
                fontWeight: FontWeight.w600,
                color: Colors.white,
                shadows: textShadow,
              ),
            ),
            Container(
              width: 1,
              height: mini ? 8 : 9,
              margin: EdgeInsets.symmetric(horizontal: mini ? 4 : 5),
              color: Colors.white60,
            ),
          ],
          Text(
            preset.serialCode,
            style: TextStyle(
              fontSize: mini ? 9.5 : 10.5,
              fontWeight: FontWeight.w800,
              color: Colors.white,
              letterSpacing: mini ? 0.3 : 0.5,
              shadows: textShadow,
            ),
          ),
        ],
      ),
    );
  }
}
