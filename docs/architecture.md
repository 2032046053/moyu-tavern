# 酒馆独立安卓 APP（Flutter + 前后端分离）全套设计方案

> **核心定位**：把“酒馆业务逻辑”彻底下沉到后端，把“视觉审美、流畅动效与单手操控手感”全部交给 Flutter 客户端。前后端完全解耦，支持先用 Mock 数据在真机上慢慢打磨 UI，再分阶段接入后端能力。

---

## 一、 总体系统架构

```mermaid
flowchart LR
    subgraph Client["Flutter 安卓端 (瘦客户端 / 极致 UI)"]
        UI["设计系统与主题引擎<br/>(气泡模式 / 沉浸阅读模式)"]
        State["状态管理 (Riverpod)"]
        LocalDB["本地缓存 (Drift / SQLite)"]
        Net["网络层 (Dio + SSE 订阅)"]
        UI <--> State
        State <--> LocalDB
        State <--> Net
    end

    subgraph Edge["网关层 (tavern.moyubooks.icu)"]
        Nginx["Nginx / Caddy<br/>HTTPS + SSE 关闭缓冲"]
    end

    subgraph Server["独立酒馆后端 (胖引擎 / 热迭代)"]
        API["REST + SSE API"]
        Engine["酒馆核心引擎<br/>Prompt 组装 / 世界书 / 正则 / 宏"]
        CardParser["Character Card V2/V3<br/>PNG Metadata 解析器"]
        Worker["异步生成任务管理器<br/>(支持切后台断线续传)"]
        API --> Engine
        API --> CardParser
        API --> Worker
    end

    subgraph Data["持久化与外部服务"]
        PG["PostgreSQL<br/>(用户/角色/会话/分支消息)"]
        OSS["对象存储 / 本地磁盘<br/>(角色卡原图/立绘/背景)"]
        LLM["各大模型 API<br/>(OpenAI 兼容 / Claude / Gemini)"]
    end

    Net <-->|"HTTPS / JWT / SSE"| Nginx
    Nginx <--> API
    Engine --> PG
    CardParser --> OSS
    Worker <--> LLM
    Worker --> PG
```

### 推荐技术栈清单

| 层级 | 推荐选型 | 为什么适合“慢慢打磨” |
| :--- | :--- | :--- |
| **安卓前端** | **Flutter 3.x (Dart)** | 自绘引擎（Impeller）保证长对话丝滑不掉帧；**Hot Reload（亚秒级热重载）** 极度适合在手机上边看边调间距、圆角、阴影、动画曲线 |
| **状态与路由** | **Riverpod + GoRouter** | 强类型、模块化，方便把 UI 层和后端数据源彻底隔离，随时切换 Mock / 真实接口 |
| **本地持久化** | **Drift (SQLite) + SharedPreferences** | 聊天记录秒开、弱网可读、主题与阅读偏好本地即时生效 |
| **后端框架** | **FastAPI (Python)** 或 **Hono / Fastify (Node.js TS)** | 见下方选型对比，两者都非常轻量且易于单人维护 |
| **数据库** | **PostgreSQL** | 树状分支消息查询稳健；后期想加长期记忆（RAG）直接开 `pgvector` 扩展 |

> [!TIP]
> **后端语言二选一建议**：
> - 如果你后续想折腾 **长期记忆（RAG）、自动总结、向量检索、Python AI 生态**，优先选 **Python + FastAPI**。
> - 如果你更熟悉前端/JS，且希望直接复用社区大量 **SillyTavern JS 正则与角色卡解析库**，优先选 **Node.js (TypeScript) + Hono**。

---

## 二、 为“好看 + 好操控”而生的前端 UI/UX 设计体系

要让界面越磨越耐看，关键在于**从第一天就抽离“设计令牌（Design Tokens）”与“交互规范”**，而不是把颜色和尺寸写死在页面里。

### 1. 视觉风格与双阅读模式
酒馆用户大多是长时间阅读者，建议内置一套可扩展的 `TavernThemeExtension`，重点打磨两种核心阅读视图（一键切换）：

* **模式 A：沉浸小说阅读模式（主打特色）**
  * **布局**：去掉传统聊天气泡框，采用全宽（左右留白 18~20dp）的精致书页排版。
  * **视觉层次**：背景叠加角色立绘/场景图 + 柔和暗角/毛玻璃遮罩；AI 回复的“对话引号内容”与*旁白/心理描写*使用不同色彩与微弱字重区分，阅读长文极度舒适。
* **模式 B：现代气泡聊天模式**
  * **布局**：类 Telegram / 极简 IM 风格，适合快节奏日常互动。
  * **配色机制**：内置 3~4 套高审美预设（例如：**深空暗夜、暖纸护眼、柔雾磨砂**），并支持提取当前角色头像主色调（`palette_generator`）动态生成微妙的主题强调色。

### 2. 单手操控与高频手势（告别网页版密密麻麻的按钮）

| 场景 | 网页酒馆痛点 | Flutter 原生操控设计 |
| :--- | :--- | :--- |
| **切换 AI 重生成回复（Swipe）** | 小箭头按钮极难单手点中 | **直接对最新一条消息左右滑动**即可切分支，底部仅显示极简页码角标（如 `2 / 3`），丝滑跟手 |
| **消息编辑 / 分叉 / 删除** | 按钮占满消息顶部破坏美感 | **长按消息**弹出磨砂玻璃上下文菜单（复制、编辑、从此处开新分支、重生成、删除），平时界面零冗余图标 |
| **输入动作/对话符号** | 手机切英文输入 `*` `"` 很烦 | 悬浮胶囊输入框上方提供可收起的**极简快捷符号条**（一键插入 `*动作*`、`「对话」`、`((OOC))` 并自动把光标移到中间） |
| **调预设 / 切世界书 / 看 Token** | 需要退出聊天进多层设置页 | **右侧边缘左滑**直接拉出半透明“当前会话控制抽屉”，随时微调温度、世界书开关、模型渠道，松手即回聊天 |
| **软键盘弹起与流式输出** | 页面抖动、遮挡输入框 | 采用 `ListView(reverse: true)` 倒序列表 + 原生 `viewInsets` 监听，键盘弹起时内容自然上推，流式输出不乱跳 |

### 3. 酒馆特色难题：状态栏 / 属性面板的原生化渲染
很多酒馆角色卡会在回复末尾输出 RPG 状态栏（时间、地点、好感度、当前心情等）。在 Flutter 中不要硬塞臃肿的网页 WebView，推荐两级策略：
1. **原生精致卡片（首选）**：在后端提示词或正则层，把状态栏统一规整为轻量结构块（例如 ```` ```status ```` 的 JSON/YAML 块）。Flutter 捕获该区块后，直接用**原生定制卡片组件**渲染（支持折叠、渐变好感度进度条、图标标签），视觉高级感远超粗糙 HTML。
2. **老卡兜底兼容**：对第三方导入的旧 HTML 状态栏，通过后端正则自动清洗提取键值对映射到通用原生卡片，保证排版绝不崩坏。

### 4. “零后端依赖”的 UI 独立打磨工作流
为了让你前期能专心把 UI 磨到极致，客户端采用 **Repository 接口隔离**：
* 内置一个 `MockChatRepository`：包含几张精美测试角色卡、长对话样本，以及**模拟真实 SSE 打字机速度的本地流式生成器**。
* 开发 UI 阶段直接连 Mock 数据，插上安卓手机运行 `flutter run`，改完圆角、阴影、动画曲线按 `r` 键 0.5 秒看真机效果，完全不被后端联调打断思路。

---

## 三、 前后端分离目录结构规划

建议建两个独立目录（或一个 Monorepo 下的两个子目录）：

### 1. Flutter 前端 (`tavern_app/`)
按“设计系统 + 业务特性”拆分，改 UI 只动 `theme/` 和 `presentation/`，绝不污染底层逻辑：

```text
tavern_app/
├── lib/
│   ├── main.dart
│   ├── core/
│   │   ├── theme/              # 颜色令牌、字体、双阅读模式 ThemeExtension
│   │   ├── network/            # Dio 封装、JWT 拦截器、SSE 流客户端
│   │   ├── storage/            # Drift 本地数据库定义
│   │   └── router/             # GoRouter 路由与平滑转场动画
│   ├── shared/
│   │   └── widgets/            # 全局复用组件（磨砂弹窗、流式 Markdown、状态栏原生卡片）
│   └── features/
│       ├── characters/         # 角色广场 / 角色卡详情 / PNG 导入
│       │   ├── data/           # Remote + Mock + Local Repository
│       │   └── presentation/   # 页面与独立 UI 组件
│       ├── chat/               # 核心聊天页 / 输入栏 / 会话侧边抽屉 / Swipe 手势
│       ├── lorebook/           # 世界书管理
│       └── settings/           # 外观定制 / 模型与预设 / 账号同步
```

### 2. 独立后端 (`tavern_server/`)

```text
tavern_server/
├── app/
│   ├── api/                    # REST 路由与 SSE 推送端点
│   ├── engine/                 # 【酒馆核心大脑】
│   │   ├── card_parser.py      # Character Card V2/V3 PNG chunk 读写
│   │   ├── lorebook_engine.py  # 关键词匹配、优先级排序、递归触发
│   │   ├── prompt_builder.py   # 预设拼接、宏替换、Token 预算裁剪
│   │   └── regex_processor.py  # 输入/输出正则脚本管道
│   ├── workers/
│   │   └── generation_hub.py   # 异步模型调用 + 内存/Redis 事件广播（断线续传核心）
│   ├── models/                 # PostgreSQL ORM 模型
│   └── services/               # 鉴权、文件存储、LLM 适配器（OpenAI/Claude/Gemini）
```

---

## 四、 核心数据模型与“切后台不断流”机制

### 1. 关键数据表设计（PostgreSQL）
* `users`：账号、JWT Refresh Token、个人全局配置（默认预设、自定义人设 Persona）。
* `characters`：角色名称、头像路径、背景立绘路径、完整 `card_data (JSONB)`（原样保留 V2/V3 规范字段，导出无损）。
* `lorebooks` & `lorebook_entries`：世界书及条目（关键词、触发概率、插入深度、Token 权重、是否常驻）。
* `presets`：采样参数（Temperature、Top-P、最大上下文）及 Prompt 编排顺序。
* `chats`：所属用户、关联角色、当前生效分支的叶节点 ID（`active_leaf_id`）、会话级覆盖配置。
* `messages`：**树状消息表**，字段含 `id`、`chat_id`、`parent_id`（支持任意楼层分叉和 Swipe）、`role`、`content`、`status`（`generating` / `done` / `aborted` / `error`）、`extra_meta (JSONB)`（存状态栏解析数据、Token 消耗）。

### 2. 移动端杀手级设计：异步生成 + SSE 断线续传

```mermaid
sequenceDiagram
    participant App as Flutter 安卓端
    participant API as 后端 API
    participant Hub as 异步生成中心
    participant LLM as 大模型接口

    App->>API: POST /chats/{id}/messages (发送消息)
    API->>Hub: 创建后台生成任务 (status=generating)
    API-->>App: 返回 message_id + task_id
    App->>API: GET /tasks/{task_id}/stream (订阅 SSE)
    Hub->>LLM: 发起流式请求
    loop 持续吐字
        LLM-->>Hub: token chunk
        Hub-->>API: 广播增量文本
        API-->>App: SSE 推送 (打字机渲染)
    end
    Note over App: 用户切后台/锁屏导致网络断开
    Hub->>LLM: 后台继续接收剩余回复直至完成
    Hub->>Hub: 完整写入 PostgreSQL (status=done)
    Note over App: 用户切回 APP
    App->>API: GET /chats/{id}/messages?after=...
    API-->>App: 拉取到已完整落库的回复，无缝衔接
```

---

## 五、 渐进式分期开发路线（不着急，步步打磨）

### Phase 0：纯前端视觉与手势实验室（推荐从这里开始）
* **目标**：先不写一行后端代码，用 `MockRepository` 在真机上把最核心的体验磨透。
* **交付物**：
  * 确立视觉基调（暗夜 / 暖纸双主题 + 字体字号系统）。
  * 磨好 3 个核心页面：**角色书架/卡片墙**、**核心聊天页（气泡/沉浸双模式 + 键盘跟手 + 悬浮输入栏）**、**右侧会话控制抽屉**。
  * 调通核心手势：左右滑切换分支、长按磨砂菜单、模拟流式打字机与原生状态栏卡片。
* **验收标准**：拿在手机上滑起来已经像一个精致的商业阅读/对话 APP。

### Phase 1：前后端分离 MVP 闭环
* **目标**：把真后端部署到 `api.tavern.moyubooks.icu`，替换掉 Mock 层。
* **交付物**：
  * JWT 登录鉴权 + 本地 Token 自动续期。
  * Character Card V2 PNG 导入导出（手机相册直接选角色卡 PNG 即可导入）。
  * OpenAI 兼容格式大模型接入 + **异步生成 + SSE 断线续传**。
  * Drift 本地缓存，保证冷启动秒开聊天记录。

### Phase 2：补齐酒馆核心灵魂能力
* **目标**：完全在后端迭代引擎，APP 端只需配合少量配置面板。
* **交付物**：
  * 世界书（Lorebook）关键词触发与递归激活引擎。
  * 预设管理（导入导出酒馆常见 Preset）与宏替换（`{{char}}`、`{{user}}`）。
  * 正则脚本管道（自动美化输出、剥离思考过程 `<think>` 折叠显示）。
  * 完整的树状对话分支管理（从任意历史楼层分叉剧情）。

### Phase 3：高阶打磨与移动端专属体验
* **目标**：拉开与网页版体验的代差。
* **交付物**：
  * **AI 回复完成系统通知**：切后台等长回复时，生成完毕弹出安卓通知栏提醒。
  * **长期记忆系统**：后端定时/按楼层自动做剧情摘要，写入上下文。
  * **应用内自更新**：后端提供一个 `/app/version` 接口，APP 启动检测新版本弹窗一键下载安装新 APK。
  * **立绘与氛围增强**：支持按情绪标签自动切换角色表情差分立绘。

---

## 六、 部署与真机开发关键配置要点

1. **Nginx / Caddy 反向代理（SSE 防卡顿必配）**：
   ```nginx
   location /api/tasks/ {
       proxy_pass http://127.0.0.1:8000;
       proxy_http_version 1.1;
       proxy_set_header Connection '';
       proxy_buffering off;          # 关键：关闭缓冲，否则流式输出会卡成一整块
       proxy_cache off;
       proxy_read_timeout 300s;      # 防止长思考模型超时断连
   }
   ```
2. **前端多环境切换（Flavor / `--dart-define`）**：
   * 开发时一键切换 `MOCK`（纯调 UI）、`DEV`（连本机局域网后端）、`PROD`（连 `https://api.tavern.moyubooks.icu`），互不干扰。
3. **自动出包**：
   * 后期配置一个 GitHub Actions 脚本，每次打 Tag 自动编译签名 Release APK 并上传，省去手动打包麻烦。
