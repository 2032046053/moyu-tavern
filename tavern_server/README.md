# 墨屿酒馆独立后端 (Tavern Server)

基于 **Python 3.12 + FastAPI + SQLAlchemy 2.0** 的独立前后端分离酒馆核心服务端。

## 已实现的核心模块

1. **账号与安全 (`/api/auth/*`)**
   - 注册、登录（PBKDF2-HMAC-SHA256 60万次哈希 + 30天持久化 JWT）
   - 旅人名片与 `{{user}}` 人设更新、密码修改、个人私有大模型 API 渠道覆盖
2. **酒馆核心引擎 (`app/engine/*`)**
   - **Character Card V2/V3 PNG 二进制解析器**：直接上传社区 PNG 角色卡图片，自动剥离 `tEXt`/`zTXt`/`iTXt` 中的 `chara`/`ccv3` 元数据与内嵌世界书，并保留原图作为背景立绘
   - **世界书递归激活引擎**：支持常驻词条 + 关键词匹配 + 2 层连锁递归激活与上下文预算控制
   - **原生状态栏与思维链清洗器**：流式阶段自动隐藏 `<think>` 与 `<status>`，生成结束自动将结构化好感度/时间/地点/心境落库推给客户端
3. **世界书库广场 (`/api/worldbooks/*`)**
   - 馆长/创作者上架新角色世界书（支持绑定附赠配套角色卡）
   - 用户免费一键下载新书入自己账号（自动解锁配套角色至个人书架，并在聊天时自动参与世界书激活）
4. **切后台不断流的异步 SSE 生成中心 (`/api/chats/*` & `/api/tasks/*`)**
   - 生成协程与客户端 HTTP 连接完全解耦：手机息屏断网后服务端继续生成并完整落库，重连即看全文
   - 支持多分支重生成（Swipe）与语音消息上传转写（`/api/audio/transcribe`）

## 服务器 3 分钟部署指南（Docker Compose）

每次代码推送到 GitHub `main` 分支后，GitHub Actions 会自动运行全套测试并构建最新镜像发布到 `ghcr.io/2032046053/moyu-tavern-server:latest`。

在你的云服务器（如 `tavern.moyubooks.icu` 所在机器）上执行：

```bash
git clone https://github.com/2032046053/moyu-tavern.git
cd moyu-tavern/tavern_server
cp .env.example .env
# 编辑 .env 填入你的 JWT_SECRET 和 LLM_API_KEY（如 DeepSeek / NewAPI 密钥）
nano .env

# 一键启动（数据自动持久化在 ./data 目录）
docker compose up -d
```

随后参考 `deploy/nginx.tavern.conf` 配置反向代理与 HTTPS，访问 `https://api.tavern.moyubooks.icu/docs` 即可查看在线交互式接口文档！


### 本地语义召回（可选）

安装 `requirements-semantic.txt` 中的 CPU 推理依赖。将多语种
`sentence-transformers/paraphrase-multilingual-MiniLM-L12-v2` 的
`tokenizer.json` 与 `onnx/model_quint8_avx2.onnx` 放入同一个目录，
将后者命名为 `model.onnx`，并将进程环境变量 `TAVERN_EMBEDDING_DIR`
指向该目录。该模型文件适用于支持 AVX2 的 x86 CPU。本项目验证的模型版本为
`ae06c001a2546bef168b9bf8f570ccb1a16aaa27`。
未配置模型时，长对话沿用关键词召回。句向量在本机计算，不向外部服务发送聊天历史。
