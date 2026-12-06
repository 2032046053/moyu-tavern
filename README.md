# 墨屿酒馆 (Moyu Tavern)

面向移动端深度重绘的独立酒馆应用（**Flutter 二次元立绘氛围风客户端 + FastAPI 前后端分离架构**）。

## 仓库目录结构

- `tavern_app/`：Flutter 安卓客户端源码（默认立绘毛玻璃氛围风，支持多主题切换、沉浸小说/气泡双模式、左右滑分支与原生状态栏卡片）
- `tavern_server/`：独立酒馆后端目录（Phase 1 接入 FastAPI + PostgreSQL + 异步 SSE 断线续传）
- `docs/architecture.md`：全套系统架构与分阶段打磨设计方案
- `.github/workflows/build-and-release.yml`：每次推送到 `main` 分支自动编译最新安卓安装包（`moyu-tavern-latest.apk`）并更新到仓库 **Releases (`latest`)**

## 如何获取最新安卓安装包

每次向 `main` 分支推送前端代码更新后，GitHub Actions 会在云端自动完成静态检查与 Release APK 打包：
1. 打开本仓库右侧的 **Releases** 页面（标签 `latest`）。
2. 直接在安卓手机上下载 `moyu-tavern-latest.apk` 安装即可体验最新改动，甚至无需在本机配置 Android Studio。
