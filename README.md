<div align="center">

<img src="tavern_app/assets/wallpapers/starlight_oracle_wide_v3.jpg" alt="墨屿酒馆 Moyu Tavern" width="100%" />

# 🏮 墨屿酒馆 · Moyu Tavern

**面向中文二次元与深度剧情玩家的四端原生级 AI 角色扮演剧场平台**

*Windows 64 位原生桌面端 · Web / PWA · iPad & 安卓平板 · Android 原生 App*

<p>
  <img src="https://img.shields.io/badge/Codebase-102%2C300%2B%20Lines-ff6b9d?style=flat-square" alt="Codebase 102,300+ Lines" />
  <img src="https://img.shields.io/badge/API%20Endpoints-147%20REST%20%26%20SSE-7c3aed?style=flat-square" alt="147 API Endpoints" />
  <img src="https://img.shields.io/badge/Automated%20Tests-210%2B%20Cases-10b981?style=flat-square" alt="210+ Automated Tests" />
  <img src="https://img.shields.io/badge/Flutter-3.50%20%7C%20Riverpod%20%7C%20GoRouter-0284c7?style=flat-square" alt="Flutter 3.50" />
  <img src="https://img.shields.io/badge/Backend-FastAPI%20%7C%20SQLAlchemy%20%7C%20WAL-059669?style=flat-square" alt="FastAPI" />
  <img src="https://img.shields.io/badge/Desktop-Win32%20C%2B%2B%20x64%20Native-2563eb?style=flat-square" alt="Win32 C++ x64" />
</p>

<p>
  <a href="https://tavern.moyubooks.icu"><strong>🌐 打开网页剧场版</strong></a> ·
  <a href="https://tavern.moyubooks.icu/downloads/MoyuTavern-Setup-win64.exe"><strong>🪟 Windows 64 位安装版</strong></a> ·
  <a href="https://tavern.moyubooks.icu/downloads/MoyuTavern-win64-portable.zip"><strong>📦 Windows 便携版</strong></a> ·
  <a href="https://tavern.moyubooks.icu/downloads/moyu-tavern-latest.apk"><strong>🤖 Android 正式签名 APK</strong></a> ·
  <a href="https://github.com/2032046053/moyu-tavern/releases/tag/latest"><strong>📜 最新 Release</strong></a>
</p>

<p>
  <sub>
    <a href="#一工程体量与核心亮点">工程体量</a> ·
    <a href="#二系统总体架构">系统架构</a> ·
    <a href="#三核心功能全景深度剖析">核心功能全景</a> ·
    <a href="#四高并发性能与工程可靠性">高并发与可靠性</a> ·
    <a href="#五仓库目录全景">目录结构</a> ·
    <a href="#六本地开发与全栈验收">本地开发</a> ·
    <a href="#七自动化-cicd-与多端原子更新">CI/CD 交付</a>
  </sub>
</p>

</div>

---

**墨屿酒馆（Moyu Tavern）** 不是简单的「API 套壳聊天框」，而是一套历经 **120+ 次正式版本持续迭代**、累计 **102,300+ 行生产级全栈源码** 的完整二次元 AI 角色扮演与互动剧场生态。

它在一套统一账号与数据体系之上，同时深度打磨了 **Windows 64 位原生桌面端（含自研 Win32 C++ 无边框窗口宿主与免管理员高定安装器）**、**Web / iOS PWA**、**iPad & 安卓平板横竖分屏布局** 以及 **Android 原生客户端**；完整兼容 **SillyTavern V2/V3 角色卡、双区递归世界书、预设编排、正则脚本、思维链折叠与状态栏提取**，并自研了 **2K 双比例动态立绘 / 真 Live2D（`.moc3`）舞台、12 情感双声道角色有声演绎（TTS）、23 套二次元高定装扮 + 8 系粒子光影、三端 10 款零墙高定字体 + 正文/对话/内心三元独立排版工坊、本地 ChatGPT/Gemini 订阅直连通道、金融级原子预占钱包结算** 与 **二次元多主题管理后台**。

---

## 一、工程体量与核心亮点

### 📊 真实代码与工程规模（基于 `main` 主分支实测统计）

| 工程维度 | 实际规模 | 核心技术栈与职责 |
| :--- | :--- | :--- |
| **跨端前端业务源码**（`tavern_app/lib`） | **113 个 Dart 文件 · 70,085 行** | Flutter 3.50 + Riverpod 2.6 + GoRouter，四端自适应剧场、立绘/Live2D 舞台、三元排版引擎、多维书库与装扮工坊 |
| **Windows 原生宿主与安装器**（`tavern_app/windows`） | **9 个原生文件 · 1,666 行** | Win32 C++ (`win32_window.cpp` / `flutter_window.cpp` / `main.cpp`) + Inno Setup 64 位免管理员高定安装脚本 |
| **Android 原生桥接层**（`tavern_app/android`） | **7 个原生文件 · 169 行** | Kotlin 原生语音录制通道、APK 后台下载校验覆盖安装、动态切换桌面 App 图标与平板多窗口分屏 |
| **后端全栈服务引擎**（`tavern_server`） | **46 个 Python 模块 · 18,643 行** | FastAPI + SQLAlchemy + SQLite WAL，**147 个 REST / SSE / 流式媒体端点**，涵盖角色/世界书/记忆/计费/TTS/订阅/管理后台 |
| **自动化回归测试体系**（`test` + `tests`） | **31 个测试套件 · 11,737 行** | **210+ 项自动化测试用例**（前端 99 项跨端布局与零溢出测试 + 后端 112 项 E2E / 并发 / 计费 / 协议 / 记忆 / 订阅测试） |
| **合计有效工程代码** | **102,300+ 行真实代码** | 不含构建产物与第三方依赖，全链路受 GitHub Actions 自动化门禁守护 |
| **内置官方高定视听资产** | **23 套主题 · 14 组 2K 动态媒体 · 10 款字体** | 26 张立绘封面 + 13 张 1080P 场景壁纸 + 9 款后端零墙缓存开源艺术字体 + 10 套二次元男女声线原型 |

### 🎨 官方 2K 双比例动态剧场视觉一览

> 桌面宽屏自动联动 **16:9 真 2K 循环动态大背景**，左翼舞台与手机端自动联动 **9:16 竖版动态立绘**，悬停按需解码、后台自动休眠，兼顾影院级画质与极致低内存占用。

| 星海圣咏 · 晶蝶神谕（2K 双版 MP4） | 星穹幻喵 · 异瞳星魅（2K 双版 MP4） |
| :---: | :---: |
| <img src="tavern_app/assets/wallpapers/starlight_oracle_wide_v3.jpg" alt="星海圣咏 2K 横版" width="100%" /> | <img src="tavern_app/assets/wallpapers/astral_neko_wide_2k.jpg" alt="星穹幻喵 2K 横版" width="100%" /> |
| **绯月妖狐 · 灵社红叶（2K 双版 MP4）** | **深渊龙姬 · 星陨殿堂（2K 双版 MP4）** |
| <img src="tavern_app/assets/wallpapers/crimson_kitsune_wide.jpg" alt="绯月妖狐 2K 横版" width="100%" /> | <img src="tavern_app/assets/wallpapers/abyss_dragon_wide.jpg" alt="深渊龙姬 2K 横版" width="100%" /> |

---

## 二、系统总体架构

```mermaid
flowchart TB
    subgraph Clients["四端统一账号客户端（Flutter 3.50 + Riverpod + GoRouter）"]
        WIN["Windows x64 原生桌面端<br/>Win32 C++ 无边框壳 · 独显优先 · TSF 中文输入法桥接<br/>media_kit 硬解 · 500MB 本地媒体缓存 · 本地订阅通道"]
        WEB["Web / iOS PWA<br/>零字体依赖矢量图标 · Service Worker<br/>微信 / 移动端 WebView 防 OOM 护航"]
        PAD["iPad & 安卓平板<br/>4 档渐进响应式断点 · 横竖分屏多窗口<br/>Retina 高清纹理池自适应"]
        AND["Android 原生 App<br/>512MB LRU 磁盘缓存 · 原生录音<br/>动态桌面图标 · 后台静默校验更新"]
    end

    subgraph Edge["接入层与原生加速（FastAPI · 147 Endpoints）"]
        API["REST & SSE 路由网关<br/>Auth(2FA/TOTP) · Characters · Worldbook · Presets<br/>Chat SSE · Model Hub · Wallet · TTS · Admin"]
        MEDIA["零墙静态与流式媒体代理<br/>/official-media (HTTP Range 30d)<br/>/api/fonts (9款正版字体双源缓存代理)<br/>/downloads (APK/Win64 原子分发)"]
    end

    subgraph Core["核心业务与并发引擎（tavern_server/app）"]
        HUB["GenerationHub 流式总控<br/>代次防复活 · 并发抢占 · 断线重连回放<br/>中止即释放上游连接与 DB 连接池"]
        RP["RP 剧本与上下文编排引擎<br/>ST V2/V3 角色卡解析 · 双区递归世界书<br/>预设/宏变量/正则 · KV-Cache 记忆召回"]
        BILL["金融级原子钱包引擎<br/>预占冻结(Hold) -> 单价快照结算(Settle)<br/>异常退回(Cancel) -> 重启自动恢复"]
        VOICE["角色情感语音导演引擎<br/>12 类情感解析 · 角色/旅人双声道归属<br/>思维链自动剥离 · 内容哈希音频缓存"]
    end

    subgraph Providers["多协议模型与语音生态"]
        LLM["云端多协议模型网关<br/>OpenAI 兼容 · Claude Native · Gemini Native"]
        LOCAL["桌面端本地订阅直连<br/>ChatGPT Plan (OAuth 自动刷新)<br/>Gemini / Antigravity 订阅通道"]
        TTS["四大 TTS 配音引擎<br/>Edge-TTS (免费兜底) · Gemini TTS<br/>OpenAI 兼容 TTS · Fish Audio"]
    end

    subgraph Storage["持久化与对象存储"]
        DB[("SQLite WAL 模式<br/>复合索引 · 原子事务")]
        FS[("受管媒体存储<br/>SHA-256 去重 · 引用计数安全清理")]
    end

    WIN & WEB & PAD & AND --> API
    WIN & WEB & PAD & AND --> MEDIA
    WIN -. 原位本地通道 .-> LOCAL
    API --> HUB & RP & BILL & VOICE
    HUB --> LLM & LOCAL
    VOICE --> TTS
    HUB & RP & BILL & VOICE --> DB
    MEDIA & API --> FS
```

---

## 三、核心功能全景深度剖析

### 1. 四端分离自适应剧场体验与 4 档渐进响应式体系
- **全形态原生布局分离**：建立 `<600px`（手机原生底栏布局）、`600~959px`（iPad / 安卓平板竖屏与分屏 2 列画廊 + 黄金阅读列）、`960~1179px`（平板横屏折叠 74px 左翼图标轨 + 侧滑抽屉防挤压）、`>=1200px`（桌面端完整三栏剧场）**4 档渐进式断点架构**。
- **桌面剧场工作台**：
  - 左翼常驻玻璃悬浮导航栏（10 项核心入口一屏直达）、多列精装海报大厅、一体化多维筛选控制台（分段轨道 + 幽灵工具组 + 杂志风轻琉璃标签带）与右侧实时角色速览档案卡；
  - 聊天室采用 **820px 黄金视觉中轴** 的三栏 Galgame 剧场布局：左翼动态立绘舞台（含羁绊好感、地点心境、一键换立绘/换背景/配音声线）、中枢清透/巨幕/纯享多模式剧情流、右翼实时会话控制台；
  - 重构版 **「世界书库」广场**：一体化分段指挥台 + 收拢搜索胶囊 + 馆藏/热门/词条多维排序 + 精选题材标签带 + 纵满精装立绘书卡（彻底消除留白空洞）+ 桌面居中琉璃书志弹窗；
  - 全局 **`Ctrl+K` 星穹命令面板**（快速搜索角色、世界书、直达全部工作台与字体/排版/主题/特效/置顶指令，完整防护中文输入法组字期误触）与 `Alt+1/2`、`Ctrl+M`、`F11` 全套桌面快捷键。
- **全站零字体依赖矢量图标 & WebView 防 OOM**：Web 端采用自绘矢量图标体系（`TavernVectorIcon`），彻底避免图标字体加载失败变方框；精准区分桌面端缩窄窗口、iPadOS 桌面伪装与手机/微信 WebView，针对移动端自动启用纹理分辨率与动态媒体防 OOM 保护。

### 2. Windows 64 位原生桌面端（深度 Win32 C++ 工程打磨）
不同于普通 Flutter 桌面打包，墨屿酒馆在 `tavern_app/windows/runner/` 中进行了 **1,458 行原生 Win32 C++ 深度定制**：
- **真无边框丝绸窗口外壳**：原生拦截 `WM_NCCALCSIZE`、`WM_NCACTIVATE`、`WM_NCPAINT`、`WM_ERASEBKGND` 并配合 `SWP_NOCOPYBITS` 与 Win11 `DWMWA_WINDOW_CORNER_PREFERENCE`，彻底消灭 Windows 经典浅蓝外框、右上角旧红叉渗出与拉伸 L 形残影；顶部集成与当前主题色实时联动的 **40px 柔雾极光自定义顶栏**（零 `Overlay` 依赖悬浮提示胶囊、📌 窗口置顶、F11 无边框全屏、0ms `PostMessage(WM_NCLBUTTONDOWN, HTCAPTION)` 原生跟手拖窗与 Win11 分屏贴靠）。
- **彻底攻克无边框中文输入法（IME）疑难杂症**：深度修复无边框窗口 `TSF / IMM32` 焦点激活桥接，并保护主 UI 线程的 COM STA 环境免受 `libmpv` 不平衡 `CoUninitialize` 破坏，保证微软拼音、搜狗、小狼毫等中文输入法丝滑上屏。
- **显卡、缩放与退出级稳定性**：
  - 导出 `NvOptimusEnablement` / `AmdPowerXpressRequestHighPerformance`，双显卡笔记本自动优先调用独立显卡渲染 2K 视频与粒子特效；
  - 窗口拉伸缩放改为原地切换 `BackdropFilter` 开关，彻底告别缩放掉帧与聊天输入焦点丢失；
  - 窗口尺寸、位置与置顶状态本地记忆，配合 **1.8 秒退出看门狗（`TerminateProcess`）** 彻底杜绝关闭窗口后 `libmpv` 后台僵尸进程残留。
- **免管理员 64 位高定安装器与独立更新通道**：使用二次元定制视觉的 Inno Setup 脚本实现 `%LOCALAPPDATA%` **免 UAC 管理员权限用户级 64 位安装**，同时提供免安装便携版 ZIP；内建 **500MB 本地动态立绘 LRU 磁盘缓存** 与完全独立于 Android 的 Windows 静默检查更新通道。

### 3. 2K 双比例动态立绘、真 Live2D 与 23 套二次元装扮工坊
- **全格式动态媒体支持**：原生兼容 **动态 WebP / GIF / MP4 / WebM** 与 **真 Live2D（`.moc3` ZIP 包）**，支持在聊天室与立绘工坊实时触发 Live2D 动作组（Motion）与表情（Expression），并彻底修复 WebView 销毁内存泄漏。
- **9:16 竖版 + 16:9 真 2K 横版双比例联动**：官方精选立绘库支持同一角色绑定「竖版立绘 + 桌面 16:9 真 2K 横版全景动态背景」双媒体联动；大厅与装扮画廊采用悬停单卡按需播放、`TickerMode` 后台自动休眠与 `media_kit` 缓冲上限治理（单路 32MB → 4MB），多卡丝滑不爆内存。
- **23 套高定二次元装扮 + 8 系电影级粒子光影**：覆盖樱粉潮流、星海圣咏、星穹幻喵、绯月妖狐、深渊龙姬、赛博霓虹、月夜酒馆等 23 套完整视觉皮肤，配套 8 系实时环境粒子（樱吹雪、光羽圣辉、星轨极光、霓虹雨丝等）与极简/精致/华丽三档特效控制、2.5D 静态立绘微呼吸与按角色独立自定义聊天背景。

### 4. 三端 10 款高定字体工坊 + 「正文 / 对话 / 内心」三元独立排版引擎
- **10 款风格迥异的正版字体，零体积膨胀、国内三端零墙直连**：
  - 内置 **默认清透** + **9 款正版 OFL 开源艺术字体**（霞鹜文楷、站酷小薇、思源宋体、站酷黄油、站酷快乐、水墨行楷、龙藏手写、芝芒行书、赛博等宽）；
  - 后端自建白名单双源 CDN 回退代理缓存（`GET /api/fonts/{font_id}`，含 `asyncio.Lock` 并发去重、临时文件原子落盘与 30 天 `immutable` 强缓存），客户端集成原生 `FontLoader` 热注入与本地磁盘永久缓存；首次选中 0ms 以系统近似字形瞬时过渡，载入完毕自动无闪烁切换真字形。
- **「正文文本 / 人物对话 / 内心旁白」三套完全独立排版工坊**：
  - 将聊天剧情彻底拆分为 **正文文本**、**人物对话（`「…」`/`『…』`/`“…”`）**、**内心旁白（`*…*` / `(角色：*…*)` / `（角色：…）`）** 三套完全独立的样式体系；
  - 每一类均可**互不干扰地单独设置**：10 款独立字体、14 款高定调色板与自由 `#RRGGBB` 十六进制色号、5 档字重（纤细 / 常规 / 适中 / 半粗 / 粗体）、`12.0 ~ 24.0pt` 独立字号、正体/斜体风格，工坊顶部内置真实剧场样张所见即所得并永久持久化。
- **根治 Windows 中日混排字重分裂与中文标签解析**：全面替换裸 `RichText` 为锁定 `Locale('zh', 'CN')` 与全 GB18030 中文主族的 `Text.rich`，彻底根除 Windows DirectWrite 下同一句对话一半粗一半细的「阴阳字」问题；自动整合括号内心旁白与中文折叠标签（`<状态栏>` / `<小剧场>` / `<思考>` / `<记忆>` / `<details>`），精准排除 `((OOC))` 与数学乘号误伤。

### 5. SillyTavern 全生态兼容：角色卡、双区世界书、预设正则与长对话记忆
- **完整角色卡生态**：支持 SillyTavern PNG V2/V3（内置损坏 PNG 分块容错回退解析）与 JSON 角色卡一键导入/导出，完整保留内嵌世界书、开场白、角色备注、动态立绘与语音配置。
- **双区世界书与递归激活**：支持单角色挂载多本世界书，区分 **静态常驻区** 与 **动态关键词/正则按需触发区**，支持按优先级排序、递归联动激活与严格 Token 预算截断；内置公共「世界书库」广场，一键领取附带配套角色的精品世界书。
- **预设编排与正则脚本引擎**：支持 SillyTavern 预设导入、拖拽调整 Prompt 顺序与 Depth 深度注入、`setvar/getvar` 变量宏与注释宏、独立 `regex-*.json` 导入、流式前缀隐藏美化、角色原生毛玻璃状态栏（时间/地点/心境/好感度进度条/内心独白）自动提取。
- **KV-Cache 友好的长对话记忆与多分支对话树**：
  - 静态设定锁定在历史插槽上方保护上游 **KV-Cache 命中折扣**，动态检索记忆自动移至历史尾部动态区，绝不污染前缀缓存；
  - 支持历史溢出片段自动召回（默认关键词召回，支持扩展本地向量语义召回）、手动/自动增量剧情摘要、多分支 Swipe 候选举例与任意节点重新生成。

### 6. 多协议大模型生态、桌面端本地订阅直连与「模型与语音接口」中心
- **全协议上游适配**：原生支持 **OpenAI 兼容接口（`/v1/chat/completions`）**、**Claude 原生协议（`/v1/messages`）** 与 **Gemini 原生协议**，自动探测拉取上游模型列表、精准诊断 401/403/Cloudflare/超时异常。
- **桌面端原位本地订阅直连（Gemini & ChatGPT Plan）**：
  - 支持在 Windows 桌面客户端内原位接入个人 **ChatGPT** 与 **Gemini（Antigravity）** 订阅通道，支持独立隔离本地模式与云端同步；
  - 完整实现 OAuth 令牌自动刷新、401 自动重试与 403 重授权引导，配备可自由定制透明玻璃外观与零 `Overlay` 滑块的 **实时订阅额度悬浮胶囊**。
- **独立「模型与语音接口」工作台（`/model-hub`）**：对话模型与配音模型独立管理，支持单 Key 一键查询批量勾选保存多个模型、多 Key 混存、独立启停/设为当前/删除；站长全局配置的多模型池与免费微软神经语音永久显示且不可误删，个人 Key 失效或超额时一键切回兜底。

### 7. 角色情感有声演绎系统（12 情感 × 双声道 TTS 导演引擎）
- **智能剧本导演解析**：后端 `dialogue_director.py` 自动从回复正文中提取台词、剥离折叠思维链与动作元标记，根据语境识别 **12 类细腻表演情感** 与 **角色 / 旅人（`traveler_name`）双声道说话人归属**，动态调校语速、音高与情感演出提示词。
- **10 套二次元声线原型 + 四大 TTS 引擎**：内置元气学妹、温柔大姐姐、清冷御姐、傲娇大小姐、腹黑执事等 10 套男女声线原型与声线工坊即时试听；无缝支持 **免费微软神经语音（Edge-TTS）**、**Gemini TTS**、**OpenAI 兼容 TTS** 与 **Fish Audio**，配合内容哈希音频缓存与全端原生播放。

### 8. 金融级原子钱包、账号隐私隔离与二次元多主题管理后台
- **金融级原子账务体系**：采用 **预占冻结（Hold）→ 单价快照精准结算（Settle）→ 异常退回（Cancel）→ 服务重启恢复未决单据** 四阶段事务状态机；余额充值、赠送、退款与兑换券核销均由数据库原子事务保护，禁止演示兜底文本扣费，支持逐条核对 Prompt / 缓存命中 / Completion Token 消费流水。
- **严谨账号安全与跨账号隔离**：支持绑定 **TOTP 两步验证器（2FA）** 与一次性备用恢复码；账号登出或遭遇 `401` 会话过期时，自动断开本机 ChatGPT / Gemini 订阅、清空账号草稿、重置书架与会话缓存，杜绝多账号切换残留。
- **二次元高定管理后台（`/admin`）**：内置多套二次元壁纸主题布局，支持官方全局多模型批量拉取与勾选展示、独立输入/缓存命中/输出单价配置、用户与兑换券管理、全局 TTS 与公告配置、上传媒体 SHA-256 去重与引用计数安全存储清理。

---

## 四、高并发性能与工程可靠性

| 工程领域 | 落地机制 |
| :--- | :--- |
| **数据库与并发连接** | SQLite 启用 `WAL` 日志模式 + 业务复合索引；SSE 长流生成期间主动释放 DB Session，彻底杜绝高并发流式对话打满数据库连接池 |
| **流式防竞态与断线回放** | `GenerationHub` 引入并发请求抢占（仅单一赢家）、代次（Generation）拦截防停止后复活、慢订阅者保护、断线重连事件回放与中止即关闭上游异步生成器 |
| **零带宽浪费的媒体与字体加速** | `/official-media/`、`/api/fonts/`、`/downloads/` 全部支持 `HTTP Range` 断点续传与 30 天 `immutable` 强缓存；安全 GZip 中间件自动跳过二进制媒体与 SSE 流 |
| **双端本地磁盘缓存体系** | Android 内置 **512 MiB**、Windows 内置 **500 MiB** 动态立绘/视频/Live2D LRU 本地磁盘缓存 + 三端字体本地磁盘缓存，重启秒开、省流量，设置页实时查看占用与一键清理 |
| **210+ 项自动化质量门禁** | 涵盖手机 320px×1.3x 极窄大字号、平板竖横分屏（768/820/1024）、桌面 1440×900 全场景零溢出测试，以及并发扣费、KV-Cache 记忆、ST 预设正则、Win32 契约、本地订阅与三元排版回归测试 |

---

## 五、仓库目录全景

```text
moyu-tavern/
├── .github/workflows/
│   ├── build-and-release.yml      # 4-Job 生产级全栈 CI/CD（全栈测试 -> Web/APK -> Win64 -> VPS 原子部署 & Release）
│   └── verify.yml                 # verify/** 分支隔离集成验证流水线
├── docs/
│   └── architecture.md            # 系统深度架构设计文档
├── tavern_app/                    # Flutter 3.50 四端统一客户端（70,085+ 行 Dart + 1,835 行原生）
│   ├── assets/                    # 26 张高清立绘封面、13 张 1080P 场景壁纸与双端 App 图标
│   ├── lib/
│   │   ├── core/
│   │   │   ├── audio/             # 跨端语音录制、情感 TTS 播放与双声道管理
│   │   │   ├── layout/            # 4 档渐进式响应式断点与平板/WebView 识别引擎
│   │   │   ├── network/           # API 网关客户端、SSE 流式消费与 401 会话隔离守卫
│   │   │   ├── platform/          # Win32 无边框顶栏、窗口控制、本地媒体缓存、本地订阅(Gemini/ChatGPT)通道
│   │   │   └── theme/             # 23 套二次元主题、10 款字体热载与正文/对话/内心三元排版模型
│   │   ├── features/
│   │   │   ├── auth/              # 多幕剧场登录页、旅人资料、TOTP 2FA 与账号状态隔离
│   │   │   ├── characters/        # 桌面剧场大厅、多维筛选控制台、角色工坊、动态立绘/Live2D 导入
│   │   │   ├── chat/              # 三栏剧场聊天室、RichRpText 三元渲染、会话抽屉、声线工坊与状态栏
│   │   │   ├── presets/           # SillyTavern 预设编排、深度注入与正则脚本工坊
│   │   │   ├── settings/          # 装扮工坊、字体工坊、三元排版工坊、模型与语音接口中心、下载中心
│   │   │   ├── wallet/            # 余额钱包、模型价格明细、兑换券与 Token 账单流水
│   │   │   └── worldbook/         # 一体化世界书库广场、居中书志详情、个人导入与双区管理
│   │   └── shared/widgets/        # 8 系粒子光影、2K 动态舞台、Ctrl+K 命令面板、可定制玻璃额度胶囊
│   ├── windows/                   # Win32 C++ 原生无边框壳、独显优先、IME 桥接与 Inno Setup 64 位安装器
│   ├── android/                   # Android 原生通道、多窗口分屏与动态桌面图标插件
│   ├── test/                      # 16 个前端测试套件（99 项跨端布局与功能回归测试）
│   ├── release_notes.json         # Android 端独立结构化更新公告
│   └── release_notes_windows.json # Windows 桌面端独立结构化更新公告
└── tavern_server/                 # FastAPI + SQLAlchemy + SQLite WAL 后端（18,643 行 Python · 147 APIs）
    ├── app/
    │   ├── api/                   # 11 大业务路由模块（Auth/Chat/Character/Worldbook/Preset/TTS/Font/Wallet/Admin/Updates）
    │   ├── core/                  # 配置中心、WAL 数据库引擎、JWT/TOTP 鉴权与安全中间件
    │   ├── engine/                # 角色卡解析、双区世界书、预设正则、宏状态栏、Prompt 编排与情感导演
    │   ├── official_media/        # 14 组官方 2K 双比例循环动态媒体（HTTP Range 强缓存托管）
    │   ├── services/              # 多协议 LLM、ChatGPT/Gemini 订阅服务、TTS、原子钱包、存储去重与双端发布
    │   └── workers/               # GenerationHub 并发流式总控与断线重连回放中心
    ├── tests/                     # 15 个后端测试套件（112 项全链路 E2E / 并发 / 计费 / 记忆 / 订阅测试）
    ├── local_chatgpt.py           # 桌面端隔离本地 ChatGPT 订阅模式入口
    ├── local_gemini.py            # 桌面端隔离本地 Gemini 订阅模式入口
    ├── LOCAL_CHATGPT.md           # 本地订阅通道使用说明
    └── README.md                  # 后端环境变量与可选本地语义召回部署指南
```

---

## 六、本地开发与全栈验收

### 1. 启动与验证后端（Python 3.12）

```bash
cd tavern_server
python -m pip install -r requirements.txt

# 运行全量 112 项后端自动化测试（含 E2E、并发扣费、世界书/预设正则、TTS、字体与订阅测试）
PYTHONPATH=. python -m pytest -v

# 启动本地热重载开发服务
python -m uvicorn app.main:app --reload --host 0.0.0.0 --port 8000
```

### 2. 启动与验证客户端（Flutter 3.50+）

```bash
cd tavern_app
flutter pub get

# 静态代码检查（0 error / 0 warning 基线）
flutter analyze --no-fatal-infos

# 运行全量 99 项跨端 Widget 与多屏幕零溢出测试
flutter test

# 按需运行对应平台
flutter run -d windows   # Windows 64 位原生桌面端
flutter run -d chrome    # Web 剧场版
flutter run -d android   # Android 真机/模拟器
```

---

## 七、自动化 CI/CD 与多端原子更新

推送至 `verify/**` 分支会自动触发 [集成验证流水线](.github/workflows/verify.yml)；推送至 `main` 分支会自动触发 **4-Job 生产级持续交付流水线**（[build-and-release.yml](.github/workflows/build-and-release.yml)）：

1. **变更范围智能检测**：自动识别后端 / 客户端变更范围，精准加速发布节奏。
2. **全栈测试 + Web / Android 正式签名 APK + VPS 生产部署**：运行完整 `pytest`、`flutter analyze` 与 `flutter test`，自动构建 Web 静态包与正式签名 APK，原子同步后端、Web 与签名 APK 至 `https://tavern.moyubooks.icu` 并滚动更新 GitHub Release `latest`。
3. **并行构建 Windows 64 位原生客户端**：在 Windows Runner 上并行编译 `x64` Release，同步产出 **免管理员 Inno Setup 高定安装包（`MoyuTavern-Setup-win64.exe`）** 与 **免安装便携压缩包（`MoyuTavern-win64-portable.zip`）**。
4. **官网直连与原子更新清单同步**：将 Windows 与 Android 产物写入独立构建目录后原子切换版本清单（`GET /api/app/windows/latest` 与 `GET /api/app/android/latest`），提供固定构建号校验链接、文件大小与 `SHA-256` 完整摘要校验、支持 `HEAD` 与 `Range` 断点续传，且发布新版本时旧版本下载地址仍保持可用。

---

## 八、深度技术文档

- 📐 [系统架构与核心设计文档](docs/architecture.md)
- ⚙️ [后端配置、环境变量与可选语义召回指南](tavern_server/README.md)
- 🔐 [桌面端本地 ChatGPT / Gemini 订阅直连说明](tavern_server/LOCAL_CHATGPT.md)
- 🚀 [最新四端发版记录与下载中心](https://github.com/2032046053/moyu-tavern/releases/tag/latest)
