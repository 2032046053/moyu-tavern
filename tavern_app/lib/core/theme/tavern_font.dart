import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;

/// 墨屿酒馆三端统一精选字体预设（Windows 桌面 / Android App / 网页端全支持）：
/// - 「默认清透」零下载即时生效；
/// - 其余 9 款正版开源高定字体采用「系统近似回退瞬时切换 + 后端 /api/fonts 零墙缓存按需热载」双引擎，
///   既不增大安装包体积，又保证三端均能 100% 真实呈现截然不同的艺术字形。
enum TavernFontPreset {
  systemDefault,
  lxgwWenKai,
  zcoolXiaoWei,
  notoSerif,
  zcoolQingKe,
  zcoolKuaiLe,
  maShanZheng,
  longCang,
  zhiMangXing,
  monoCyber,
}

extension TavernFontPresetMeta on TavernFontPreset {
  /// 后端 `/api/fonts/<cloudId>` 对应标识；本地默认字体为 null
  String? get cloudId => switch (this) {
        TavernFontPreset.systemDefault => null,
        TavernFontPreset.lxgwWenKai => 'lxgw_wenkai',
        TavernFontPreset.zcoolXiaoWei => 'zcool_xiaowei',
        TavernFontPreset.notoSerif => 'noto_serif_sc',
        TavernFontPreset.zcoolQingKe => 'zcool_qingke',
        TavernFontPreset.zcoolKuaiLe => 'zcool_kuaile',
        TavernFontPreset.maShanZheng => 'ma_shan_zheng',
        TavernFontPreset.longCang => 'long_cang',
        TavernFontPreset.zhiMangXing => 'zhi_mang_xing',
        TavernFontPreset.monoCyber => 'jetbrains_mono',
      };

  bool get isCloudFont => cloudId != null;

  /// Flutter FontLoader 注册字体族名
  String? get registeredFamily =>
      cloudId == null ? null : 'MoyuFont_$cloudId';

  String get label => switch (this) {
        TavernFontPreset.systemDefault => '默认清透',
        TavernFontPreset.lxgwWenKai => '霞鹜文楷',
        TavernFontPreset.zcoolXiaoWei => '站酷小薇',
        TavernFontPreset.notoSerif => '思源宋体',
        TavernFontPreset.zcoolQingKe => '站酷黄油',
        TavernFontPreset.zcoolKuaiLe => '站酷快乐',
        TavernFontPreset.maShanZheng => '水墨行楷',
        TavernFontPreset.longCang => '龙藏手写',
        TavernFontPreset.zhiMangXing => '芝芒行书',
        TavernFontPreset.monoCyber => '赛博等宽',
      };

  String get badge => switch (this) {
        TavernFontPreset.systemDefault => '现代清晰',
        TavernFontPreset.lxgwWenKai => '轻小说神体',
        TavernFontPreset.zcoolXiaoWei => '纤雅明体',
        TavernFontPreset.notoSerif => '出版书卷',
        TavernFontPreset.zcoolQingKe => '轻漫圆角',
        TavernFontPreset.zcoolKuaiLe => '软萌元气',
        TavernFontPreset.maShanZheng => '国风毛笔',
        TavernFontPreset.longCang => '钢笔手账',
        TavernFontPreset.zhiMangXing => '江湖墨韵',
        TavernFontPreset.monoCyber => '科幻终端',
      };

  String get description => switch (this) {
        TavernFontPreset.systemDefault => '系统原生高清晰无衬线，长读久看不累眼',
        TavernFontPreset.lxgwWenKai => '温润手写文楷笔意，二次元轻小说人气之选',
        TavernFontPreset.zcoolXiaoWei => '纤细精致的高定艺术宋体，唯美剧场氛围拉满',
        TavernFontPreset.notoSerif => '经典出版级典雅宋体，沉浸长篇剧情绝配',
        TavernFontPreset.zcoolQingKe => '清爽微圆角现代漫风，轻快明亮有呼吸感',
        TavernFontPreset.zcoolKuaiLe => '圆润软萌的甜系气泡字形，日常甜宠超搭',
        TavernFontPreset.maShanZheng => '潇洒飘逸东方行楷，古风仙侠武侠氛围绝佳',
        TavernFontPreset.longCang => '细腻温柔的钢笔随笔笔迹，仿佛纸笺书信',
        TavernFontPreset.zhiMangXing => '灵动潇洒的书卷行书，奇幻史诗剧场韵味',
        TavernFontPreset.monoCyber => '等宽清晰数字与电码韵律，科幻跑团控最爱',
      };

  String get samplePreview => switch (this) {
        TavernFontPreset.systemDefault => '星光落进檐角，她抬眸浅笑：「今晚的风真温柔。」',
        TavernFontPreset.lxgwWenKai => '窗外细雨微凉，翻开今夜温柔的轻小说篇章。',
        TavernFontPreset.zcoolXiaoWei => '月色淌过彩绘穹顶，轻声诉说未完的旧梦。',
        TavernFontPreset.notoSerif => '墨香与灯火交织，字字如纸页般沉静耐读。',
        TavernFontPreset.zcoolQingKe => '元气满满的午后茶歇，一起开启轻快日常吧♪',
        TavernFontPreset.zcoolKuaiLe => '草莓汽水冒泡啦！今天也要和你贴贴哦~',
        TavernFontPreset.maShanZheng => '剑影寒光映雪夜，一壶清酒敬江湖风云。',
        TavernFontPreset.longCang => '在微黄台灯下写一封只寄给你的悄悄话。',
        TavernFontPreset.zhiMangXing => '星河倒悬古殿外，且听今宵长歌一曲。',
        TavernFontPreset.monoCyber => 'LINK_ONLINE // 09:42 · 同步率 99.8% 已就绪',
      };

  /// 解析当前平台下用于 `ThemeData.fontFamily` / 剧情正文的字体族名
  /// - [forProse] 为 true 时（聊天剧情正文/对话/内心旁白），Windows 默认字体直接使用完整
  ///   GB18030 中文主族 `Microsoft YaHei UI`，避免无汉字的 `Segoe UI Variable` 在带字重时
  ///   触发 DirectWrite 跨日文字体回退导致同句汉字一半粗一半细。
  String? resolvePrimaryFamily({bool forProse = false}) {
    if (registeredFamily != null) return registeredFamily;
    final isWindows =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
    if (isWindows) {
      return forProse ? 'Microsoft YaHei UI' : 'Segoe UI Variable';
    }
    return null;
  }

  /// 解析跨端回退字体链（云端字形下载中 0ms 即先以相近系统字形呈现，下载完自动无感切真字形）
  List<String> resolveFallbackFamilies({bool forProse = false}) {
    final isWindows =
        !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;
    final baseCjk = isWindows
        ? (forProse
            ? const <String>[
                'Microsoft YaHei UI',
                'Microsoft YaHei',
                'SimHei',
                'PingFang SC',
                'Noto Sans SC',
                'sans-serif',
              ]
            : const <String>[
                'Microsoft YaHei UI',
                'Segoe UI',
                'PingFang SC',
                'Noto Sans SC',
                'sans-serif',
              ])
        : const <String>[
            'PingFang SC',
            'Hiragino Sans GB',
            'Noto Sans CJK SC',
            'Microsoft YaHei UI',
            'sans-serif',
          ];

    return switch (this) {
      TavernFontPreset.systemDefault => baseCjk,
      TavernFontPreset.lxgwWenKai => <String>[
          'KaiTi',
          'STKaiti',
          'Kaiti SC',
          ...baseCjk,
        ],
      TavernFontPreset.zcoolXiaoWei ||
      TavernFontPreset.notoSerif => <String>[
          'STSong',
          'Songti SC',
          'NSimSun',
          'SimSun',
          'Noto Serif CJK SC',
          'serif',
          ...baseCjk,
        ],
      TavernFontPreset.zcoolQingKe ||
      TavernFontPreset.zcoolKuaiLe => <String>[
          'YouYuan',
          'Yuanti SC',
          ...baseCjk,
        ],
      TavernFontPreset.maShanZheng ||
      TavernFontPreset.zhiMangXing => <String>[
          'STKaiti',
          'KaiTi',
          'Kaiti SC',
          'serif',
          ...baseCjk,
        ],
      TavernFontPreset.longCang => <String>[
          'FangSong',
          'STFangsong',
          'KaiTi',
          ...baseCjk,
        ],
      TavernFontPreset.monoCyber => <String>[
          'Cascadia Mono',
          'Consolas',
          'SF Mono',
          'monospace',
          ...baseCjk,
        ],
    };
  }

  static TavernFontPreset fromStorageKey(String? raw) {
    final clean = raw?.trim() ?? '';
    if (clean.isEmpty) return TavernFontPreset.systemDefault;
    for (final preset in TavernFontPreset.values) {
      if (preset.name == clean || preset.cloudId == clean) {
        return preset;
      }
    }
    return TavernFontPreset.systemDefault;
  }
}
