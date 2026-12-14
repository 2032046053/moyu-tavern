#include "flutter_window.h"

#include <cstdint>
#include <optional>
#include <variant>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());

  desktop_window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "icu.moyubooks.tavern/desktop_window",
          &flutter::StandardMethodCodec::GetInstance());
  desktop_window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        const std::string& method = call.method_name();
        if (method == "toggleFullscreen") {
          result->Success(flutter::EncodableValue(this->ToggleFullscreen()));
        } else if (method == "isFullscreen") {
          result->Success(flutter::EncodableValue(this->IsFullscreen()));
        } else if (method == "setFullscreen") {
          bool target = false;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = map->find(flutter::EncodableValue("fullscreen"));
            if (it != map->end()) {
              if (const auto* flag = std::get_if<bool>(&it->second)) {
                target = *flag;
              }
            }
          }
          result->Success(flutter::EncodableValue(this->SetFullscreen(target)));
        } else if (method == "startDragging") {
          result->Success(flutter::EncodableValue(this->StartDragging()));
        } else if (method == "minimize") {
          this->Minimize();
          result->Success(flutter::EncodableValue(true));
        } else if (method == "toggleMaximize") {
          result->Success(flutter::EncodableValue(this->ToggleMaximize()));
        } else if (method == "isMaximized") {
          result->Success(flutter::EncodableValue(this->IsWindowMaximized()));
        } else if (method == "closeWindow") {
          this->CloseWindow();
          result->Success(flutter::EncodableValue(true));
        } else if (method == "setAlwaysOnTop") {
          bool on_top = false;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = map->find(flutter::EncodableValue("alwaysOnTop"));
            if (it != map->end()) {
              if (const auto* flag = std::get_if<bool>(&it->second)) {
                on_top = *flag;
              }
            }
          }
          result->Success(flutter::EncodableValue(this->SetAlwaysOnTop(on_top)));
        } else if (method == "isAlwaysOnTop") {
          result->Success(flutter::EncodableValue(this->IsAlwaysOnTop()));
        } else if (method == "getWindowState") {
          flutter::EncodableMap state;
          state[flutter::EncodableValue("isMaximized")] =
              flutter::EncodableValue(this->IsWindowMaximized());
          state[flutter::EncodableValue("isFullscreen")] =
              flutter::EncodableValue(this->IsFullscreen());
          state[flutter::EncodableValue("isAlwaysOnTop")] =
              flutter::EncodableValue(this->IsAlwaysOnTop());
          result->Success(flutter::EncodableValue(state));
        } else if (method == "ensureImeFocus") {
          result->Success(
              flutter::EncodableValue(this->EnsureChildImeFocus(false)));
        } else if (method == "retainComSta") {
          int count = 1;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = map->find(flutter::EncodableValue("count"));
            if (it != map->end()) {
              if (const auto* val32 = std::get_if<int32_t>(&it->second)) {
                count = static_cast<int>(*val32);
              } else if (const auto* val64 =
                             std::get_if<int64_t>(&it->second)) {
                count = static_cast<int>(*val64);
              }
            }
          }
          result->Success(
              flutter::EncodableValue(this->RetainMainThreadComSta(count)));
        } else if (method == "setBackgroundColor") {
          uint32_t argb = 0xFF121420u;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = map->find(flutter::EncodableValue("color"));
            if (it != map->end()) {
              if (const auto* val32 = std::get_if<int32_t>(&it->second)) {
                argb = static_cast<uint32_t>(*val32);
              } else if (const auto* val64 =
                             std::get_if<int64_t>(&it->second)) {
                argb = static_cast<uint32_t>(*val64);
              }
            }
          }
          this->SetBackgroundColor(argb);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "setCloseToTray") {
          bool enabled = false;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = map->find(flutter::EncodableValue("enabled"));
            if (it != map->end()) {
              if (const auto* flag = std::get_if<bool>(&it->second)) {
                enabled = *flag;
              }
            }
          }
          this->SetCloseToTray(enabled);
          result->Success(flutter::EncodableValue(true));
        } else if (method == "hideToTray") {
          result->Success(flutter::EncodableValue(this->HideToTray()));
        } else if (method == "restoreFromTray") {
          result->Success(flutter::EncodableValue(this->RestoreFromTray()));
        } else if (method == "forceQuit") {
          this->ForceQuitWindow();
          result->Success(flutter::EncodableValue(true));
        } else if (method == "setBossKey") {
          bool enabled = false;
          std::string combo = "alt+grave";
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it_en = map->find(flutter::EncodableValue("enabled"));
            if (it_en != map->end()) {
              if (const auto* flag = std::get_if<bool>(&it_en->second)) {
                enabled = *flag;
              }
            }
            auto it_combo = map->find(flutter::EncodableValue("combo"));
            if (it_combo != map->end()) {
              if (const auto* str = std::get_if<std::string>(&it_combo->second)) {
                combo = *str;
              }
            }
          }
          result->Success(
              flutter::EncodableValue(this->SetBossKeyConfig(enabled, combo)));
        } else if (method == "getAutoStart") {
          result->Success(
              flutter::EncodableValue(Win32Window::GetAutoStartEnabled()));
        } else if (method == "setAutoStart") {
          bool enabled = false;
          if (const auto* map =
                  std::get_if<flutter::EncodableMap>(call.arguments())) {
            auto it = map->find(flutter::EncodableValue("enabled"));
            if (it != map->end()) {
              if (const auto* flag = std::get_if<bool>(&it->second)) {
                enabled = *flag;
              }
            }
          }
          result->Success(
              flutter::EncodableValue(Win32Window::SetAutoStartEnabled(enabled)));
        } else {
          result->NotImplemented();
        }
      });

  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  desktop_window_channel_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

void FlutterWindow::OnWindowStateChanged() {
  if (!desktop_window_channel_) {
    return;
  }
  flutter::EncodableMap state;
  state[flutter::EncodableValue("isMaximized")] =
      flutter::EncodableValue(this->IsWindowMaximized());
  state[flutter::EncodableValue("isFullscreen")] =
      flutter::EncodableValue(this->IsFullscreen());
  state[flutter::EncodableValue("isAlwaysOnTop")] =
      flutter::EncodableValue(this->IsAlwaysOnTop());
  desktop_window_channel_->InvokeMethod(
      "windowStateChanged",
      std::make_unique<flutter::EncodableValue>(state));
}

void FlutterWindow::OnWindowResizeStateChanged(bool is_resizing) {
  if (!desktop_window_channel_) {
    return;
  }
  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("isResizing")] =
      flutter::EncodableValue(is_resizing);
  desktop_window_channel_->InvokeMethod(
      "windowResizeStateChanged",
      std::make_unique<flutter::EncodableValue>(payload));
}

void FlutterWindow::OnBossKeyToggled(bool hidden) {
  if (!desktop_window_channel_) {
    return;
  }
  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("hidden")] =
      flutter::EncodableValue(hidden);
  desktop_window_channel_->InvokeMethod(
      "bossKeyToggled",
      std::make_unique<flutter::EncodableValue>(payload));
}

void FlutterWindow::OnFilesDropped(const std::vector<std::string>& paths) {
  if (!desktop_window_channel_) {
    return;
  }
  flutter::EncodableList list;
  list.reserve(paths.size());
  for (const auto& p : paths) {
    list.emplace_back(p);
  }
  flutter::EncodableMap payload;
  payload[flutter::EncodableValue("paths")] = flutter::EncodableValue(list);
  desktop_window_channel_->InvokeMethod(
      "filesDropped",
      std::make_unique<flutter::EncodableValue>(payload));
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
