# Tavern App (Phase 0：视觉与手势打磨原型)

本工程为 **Flutter（路线 A）+ 前后端分离酒馆安卓 APP** 的 Phase 0 原型，内置完整 Mock 数据与模拟流式打字机，**无需后端即可在真机上用热重载（Hot Reload）反复打磨界面与单手手感**。

## 当前已实现功能
- **3 套精致主题**：深空暗夜（Midnight）、暖纸阅读（Warm Paper）、柔雾暮色（Dusk Glass），支持动态字号调整。
- **双阅读模式一键切换**：
  - **沉浸小说模式**：全宽排布、引号对话高亮、斜体动作柔化，适合长文 RP。
  - **现代气泡模式**：简洁 IM 风格，适合轻量快聊。
- **高频单手操控**：
  - 最新 AI 回复支持**左右滑动（Swipe）**直接切换分支版本。
  - **长按任意消息**弹出磨砂操作面板（复制 / 编辑 / 重新生成 / 删除）。
  - 底部悬浮胶囊输入栏 + 可收起**快捷符号条**（`*动作*`、`「对话」`、`((OOC))`，自动定位光标到符号中间）。
  - 右侧边缘左滑或点右上角图标呼出**当前会话控制抽屉**（切模式、切主题、调字号、开关世界书、调温度、看 Mock Token 占用）。
- **原生状态栏卡片**：自动解析回复中的状态数据，用可折叠的原生卡片渲染时间、地点、心情与好感度进度条。

## 本地运行步骤（Windows）

1. 安装 [Flutter SDK](https://docs.flutter.dev/get-started/install/windows/mobile) 与 Android Studio（或 Android Command-line Tools）。
2. 在本目录下生成安卓原生壳（不会覆盖 `lib/` 和 `pubspec.yaml`）：
   ```powershell
   flutter create --platforms=android .
   ```
3. 拉取依赖并连接安卓手机（开启 USB 调试）或启动模拟器运行：
   ```powershell
   flutter pub get
   flutter run
   ```
4. 调试 UI 时，修改 `lib/core/theme/tavern_theme.dart` 或任意页面后在终端按 `r` 即可亚秒级热重载。
