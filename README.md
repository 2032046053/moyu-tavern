# 墨屿酒馆（Moyu Tavern）

墨屿酒馆是一款支持网页、iOS 主屏幕和 Android 的中文 AI 角色扮演应用。你可以带着自己的角色卡和世界书开一场对话，为同一段剧情保留不同回复，再沿喜欢的分支继续写下去。

[打开网页版](https://tavern.moyubooks.icu) · [下载 Android 正式签名 APK](https://tavern.moyubooks.icu/downloads/moyu-tavern-latest.apk) · [查看发布记录](https://github.com/2032046053/moyu-tavern/releases/tag/latest)

## 第一次进酒馆

Android 版本会在启动或返回前台时检查正式 APK。发现新版后，点「下载并安装」，按系统提示确认覆盖安装。也可以在设置中点「检查应用更新」。版本检查和安装包下载均通过 `tavern.moyubooks.icu`，安装前校验大小、SHA-256、包名及构建号。使用 Build #42 及更早版本的用户，如果受网络限制无法连接 GitHub，请通过上方酒馆域名的下载链接手动覆盖安装一次，之后使用新的应用内更新渠道。

正式流水线将签名 APK 同步到 VPS 的 `tavern_server/data/android-releases/`，完整写入独立构建目录后原子切换版本清单。`GET /api/app/android/latest` 返回构建号、大小和 SHA-256，`GET /downloads/moyu-tavern-latest.apk` 直接提供最新安装包，支持 HEAD 和 Range。App 使用含构建号和摘要的固定版本地址下载，发布新版本时旧地址仍可用。GitHub Release 同时保留备用下载。可用性仍取决于用户到酒馆服务器的实际网络连接。

Android 媒体磁盘缓存会复用已完整读取的图片、动图、循环视频及 Live2D 资源，重启后继续读取本地文件。缓存上限为 512 MiB，按最近使用情况淘汰，可在设置的「媒体缓存」中查看占用并清理。有效期遵循资源服务器的策略，未声明策略的公开资源默认缓存一天，过期后校验更新。首次加载、资源地址变化或系统清理缓存后需要重新下载。

1. 在网页或 Android 应用注册并登录，在设置里填写旅人名片，让角色知道该如何称呼你。iPhone 用户可以在 Safari 分享菜单里选择「添加到主屏幕」。
2. 从世界书库领取带配套角色的作品，或在角色工坊导入自己的 PNG / JSON 角色卡。
3. 从书架选择角色开始对话。需要调整模型、记忆或剧情分支时，打开聊天页的会话设置。更多操作见应用内的新手指南。

## 创作与对话

| 功能 | 可以做什么 |
| --- | --- |
| 角色卡与世界书 | 导入、导出 PNG / JSON 角色卡，保留内嵌世界书。常驻词条和命中关键词的词条按预算进入上下文，亦支持递归触发。 |
| 玩家身份与分支 | 设置旅人人设，查看流式回复。对同一轮重新生成并切换候选回复，保留不同剧情走向。 |
| 长对话记忆 | 从历史中召回相关片段，也可以在会话里开启模型摘要。模型摘要会产生调用费用。部署者可安装本地向量模型提升语义召回，默认使用关键词召回。 |
| 模型与钱包 | 可使用站点配置的模型渠道或个人 API 渠道。站点渠道按配置结算，钱包记录可用于核对消费。 |
| 外观与账号 | 可设置主题、聊天背景和 Android 桌面图标。账号支持绑定 TOTP 验证器并生成备用恢复码。 |

## 开发与验证

客户端位于 `tavern_app/`，基于 Flutter、Riverpod 和 go_router。后端位于 `tavern_server/`，使用 FastAPI、SQLAlchemy 和 SQLite。以下命令分别从仓库根目录开始运行。

**后端**需要 Python 3.12，建议在独立虚拟环境中运行。

```sh
cd tavern_server
python -m pip install -r requirements.txt
python -m pytest
python -m uvicorn app.main:app --reload
```

**客户端**需要 Flutter SDK。

```sh
cd tavern_app
flutter pub get
flutter analyze --no-fatal-infos
flutter test
```

推送到 `verify/**` 分支会触发[集成验证](.github/workflows/verify.yml)。推送到 `main` 后，[生产流水线](.github/workflows/build-and-release.yml)运行后端测试并部署到 VPS。当发布提交包含客户端改动时，还会运行 Flutter 检查和测试、部署 Web 并更新固定下载地址的正式签名 APK。

[后端配置与可选语义召回](tavern_server/README.md) · [架构设计文档](docs/architecture.md)
