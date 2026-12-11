#include "win32_window.h"

#include <cstdint>
#include <dwmapi.h>
#include <flutter_windows.h>
#include <windowsx.h>
#ifdef IsMaximized
#undef IsMaximized
#endif

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

#ifndef DWMWA_WINDOW_CORNER_PREFERENCE
#define DWMWA_WINDOW_CORNER_PREFERENCE 33
#endif

#ifndef SM_CXPADDEDBORDER
#define SM_CXPADDEDBORDER 92
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr const wchar_t kChildHostPropName[] = L"MoyuTavernWin32Host";

using GetSystemMetricsForDpiFn = int(WINAPI*)(int nIndex, UINT dpi);

int GetSystemMetricForWindowDpi(int index, UINT dpi) {
  static auto* fn = reinterpret_cast<GetSystemMetricsForDpiFn>(
      GetProcAddress(GetModuleHandleW(L"user32.dll"),
                     "GetSystemMetricsForDpi"));
  if (fn != nullptr && dpi > 0) {
    return fn(index, dpi);
  }
  return GetSystemMetrics(index);
}

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;

  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW,
      Scale(origin.x, scale_factor), Scale(origin.y, scale_factor),
      Scale(size.width, scale_factor), Scale(size.height, scale_factor),
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);
  RestoreSavedPlacement();

  // 触发 WM_NCCALCSIZE 移除顶部黑色系统标题栏，同时保留 Windows 11 原生圆角与 DWM 阴影
  SetWindowPos(window, nullptr, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                   SWP_FRAMECHANGED);

  return OnCreate();
}

bool Win32Window::Show() {
  const bool shown = ShowWindow(
      window_handle_, start_maximized_ ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL);
  OnWindowStateChanged();
  return shown;
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_DESTROY:
      SaveCurrentPlacement();
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_NCCALCSIZE: {
      // 无边框沉浸式窗口：移除原生黑色标题栏，仅在最大化时内收系统溢出边框防止顶栏被裁切
      if (wparam == TRUE && !is_fullscreen_) {
        if (IsZoomed(hwnd)) {
          auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
          const UINT dpi = FlutterDesktopGetDpiForHWND(hwnd);
          const int pad = GetSystemMetricForWindowDpi(SM_CXPADDEDBORDER, dpi);
          const int border_x =
              GetSystemMetricForWindowDpi(SM_CXSIZEFRAME, dpi) + pad;
          const int border_y =
              GetSystemMetricForWindowDpi(SM_CYSIZEFRAME, dpi) + pad;
          params->rgrc[0].left += border_x;
          params->rgrc[0].top += border_y;
          params->rgrc[0].right -= border_x;
          params->rgrc[0].bottom -= border_y;
        }
        return 0;
      }
      break;
    }

    case WM_NCHITTEST: {
      if (!is_fullscreen_ && !IsZoomed(hwnd)) {
        const POINT pt = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
        const LRESULT edge = HitTestResizeBorder(hwnd, pt);
        if (edge != HTCLIENT) {
          return edge;
        }
      }
      break;
    }

    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      OnWindowStateChanged();
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_GETMINMAXINFO: {
      UINT dpi = FlutterDesktopGetDpiForHWND(hwnd);
      double scale_factor = dpi > 0 ? dpi / 96.0 : 1.0;
      auto* mmi = reinterpret_cast<MINMAXINFO*>(lparam);
      mmi->ptMinTrackSize.x = Scale(800, scale_factor);
      mmi->ptMinTrackSize.y = Scale(560, scale_factor);
      return 0;
    }

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  if (child_content_ != nullptr && original_child_wndproc_ != nullptr) {
    SetWindowLongPtr(child_content_, GWLP_WNDPROC,
                     reinterpret_cast<LONG_PTR>(original_child_wndproc_));
    RemovePropW(child_content_, kChildHostPropName);
    original_child_wndproc_ = nullptr;
  }
  child_content_ = nullptr;

  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

LRESULT Win32Window::HitTestResizeBorder(HWND hwnd,
                                         POINT screen_pt) const noexcept {
  RECT win_rect{};
  if (!GetWindowRect(hwnd, &win_rect)) {
    return HTCLIENT;
  }
  const UINT dpi = FlutterDesktopGetDpiForHWND(hwnd);
  const double scale = dpi > 0 ? (dpi / 96.0) : 1.0;
  const int border = Scale(6, scale);

  const bool on_left =
      screen_pt.x >= win_rect.left && screen_pt.x < win_rect.left + border;
  const bool on_right =
      screen_pt.x <= win_rect.right && screen_pt.x > win_rect.right - border;
  const bool on_top =
      screen_pt.y >= win_rect.top && screen_pt.y < win_rect.top + border;
  const bool on_bottom =
      screen_pt.y <= win_rect.bottom && screen_pt.y > win_rect.bottom - border;

  if (on_top && on_left) return HTTOPLEFT;
  if (on_top && on_right) return HTTOPRIGHT;
  if (on_bottom && on_left) return HTBOTTOMLEFT;
  if (on_bottom && on_right) return HTBOTTOMRIGHT;
  if (on_left) return HTLEFT;
  if (on_right) return HTRIGHT;
  if (on_top) return HTTOP;
  if (on_bottom) return HTBOTTOM;
  return HTCLIENT;
}

LRESULT CALLBACK Win32Window::ChildHitTestSubclassProc(
    HWND const window,
    UINT const message,
    WPARAM const wparam,
    LPARAM const lparam) noexcept {
  auto* host =
      reinterpret_cast<Win32Window*>(GetPropW(window, kChildHostPropName));
  if (host != nullptr && message == WM_NCHITTEST && host->window_handle_ &&
      !host->is_fullscreen_ && !IsZoomed(host->window_handle_)) {
    const POINT pt = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
    if (host->HitTestResizeBorder(host->window_handle_, pt) != HTCLIENT) {
      return HTTRANSPARENT;
    }
  }
  if (host != nullptr && host->original_child_wndproc_ != nullptr) {
    return CallWindowProc(host->original_child_wndproc_, window, message,
                          wparam, lparam);
  }
  return DefWindowProc(window, message, wparam, lparam);
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  SetPropW(content, kChildHostPropName, reinterpret_cast<HANDLE>(this));
  original_child_wndproc_ = reinterpret_cast<WNDPROC>(
      SetWindowLongPtr(content, GWLP_WNDPROC,
                       reinterpret_cast<LONG_PTR>(ChildHitTestSubclassProc)));
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::UpdateTheme(HWND const window) {
  BOOL enable_dark_mode = TRUE;
  DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                        &enable_dark_mode, sizeof(enable_dark_mode));
  // Windows 11 原生现代大圆角 + 保留 1px DWM 柔和外投影（旧版 Win10 自动安全忽略圆角属性）
  const DWORD round_pref = 2;  // DWMWCP_ROUND
  DwmSetWindowAttribute(window, DWMWA_WINDOW_CORNER_PREFERENCE, &round_pref,
                        sizeof(round_pref));
  const MARGINS shadow_margins = {0, 0, 1, 0};
  DwmExtendFrameIntoClientArea(window, &shadow_margins);
}

bool Win32Window::StartDragging() {
  if (!window_handle_ || is_fullscreen_) {
    return false;
  }
  ReleaseCapture();
  SendMessage(window_handle_, WM_NCLBUTTONDOWN, HTCAPTION, 0);
  return true;
}

void Win32Window::Minimize() {
  if (window_handle_) {
    ShowWindow(window_handle_, SW_MINIMIZE);
  }
}

bool Win32Window::ToggleMaximize() {
  if (!window_handle_) {
    return false;
  }
  if (is_fullscreen_) {
    SetFullscreen(false);
    return IsWindowMaximized();
  }
  ShowWindow(window_handle_, IsZoomed(window_handle_) ? SW_RESTORE : SW_MAXIMIZE);
  OnWindowStateChanged();
  return IsWindowMaximized();
}

bool Win32Window::IsWindowMaximized() const {
  return window_handle_ != nullptr && IsZoomed(window_handle_) != FALSE;
}

void Win32Window::CloseWindow() {
  if (window_handle_) {
    PostMessage(window_handle_, WM_CLOSE, 0, 0);
  }
}

bool Win32Window::SetAlwaysOnTop(bool on_top) {
  if (!window_handle_) {
    return false;
  }
  SetWindowPos(window_handle_, on_top ? HWND_TOPMOST : HWND_NOTOPMOST, 0, 0, 0,
               0, SWP_NOMOVE | SWP_NOSIZE | SWP_NOACTIVATE);
  is_always_on_top_ = on_top;
  OnWindowStateChanged();
  return is_always_on_top_;
}

bool Win32Window::ToggleFullscreen() {
  return SetFullscreen(!is_fullscreen_);
}

bool Win32Window::SetFullscreen(bool fullscreen) {
  if (!window_handle_ || is_fullscreen_ == fullscreen) {
    return is_fullscreen_;
  }
  if (fullscreen) {
    saved_placement_.length = sizeof(WINDOWPLACEMENT);
    GetWindowPlacement(window_handle_, &saved_placement_);
    saved_style_ = GetWindowLong(window_handle_, GWL_STYLE);
    saved_ex_style_ = GetWindowLong(window_handle_, GWL_EXSTYLE);

    MONITORINFO mi{};
    mi.cbSize = sizeof(MONITORINFO);
    HMONITOR monitor =
        MonitorFromWindow(window_handle_, MONITOR_DEFAULTTONEAREST);
    if (GetMonitorInfo(monitor, &mi)) {
      SetWindowLong(
          window_handle_, GWL_STYLE,
          saved_style_ & ~(WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX |
                           WS_MAXIMIZEBOX | WS_SYSMENU));
      SetWindowLong(
          window_handle_, GWL_EXSTYLE,
          saved_ex_style_ & ~(WS_EX_DLGMODALFRAME | WS_EX_WINDOWEDGE |
                              WS_EX_CLIENTEDGE | WS_EX_STATICEDGE));
      SetWindowPos(
          window_handle_, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top,
          mi.rcMonitor.right - mi.rcMonitor.left,
          mi.rcMonitor.bottom - mi.rcMonitor.top,
          SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
      is_fullscreen_ = true;
    }
  } else {
    SetWindowLong(window_handle_, GWL_STYLE, saved_style_);
    SetWindowLong(window_handle_, GWL_EXSTYLE, saved_ex_style_);
    SetWindowPlacement(window_handle_, &saved_placement_);
    SetWindowPos(window_handle_, is_always_on_top_ ? HWND_TOPMOST : HWND_NOTOPMOST,
                 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
    is_fullscreen_ = false;
  }
  OnWindowStateChanged();
  return is_fullscreen_;
}

void Win32Window::SaveCurrentPlacement() {
  if (!window_handle_) {
    return;
  }
  WINDOWPLACEMENT wp{};
  wp.length = sizeof(WINDOWPLACEMENT);
  if (is_fullscreen_) {
    wp = saved_placement_;
  } else if (!GetWindowPlacement(window_handle_, &wp)) {
    return;
  }
  const RECT& rc = wp.rcNormalPosition;
  const int width = rc.right - rc.left;
  const int height = rc.bottom - rc.top;
  if (width < 400 || height < 300) {
    return;
  }
  HKEY hkey = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, L"Software\\MoyuBooks\\MoyuTavern", 0,
                      nullptr, 0, KEY_WRITE, nullptr, &hkey,
                      nullptr) != ERROR_SUCCESS) {
    return;
  }
  const DWORD left = static_cast<DWORD>(rc.left);
  const DWORD top = static_cast<DWORD>(rc.top);
  const DWORD w = static_cast<DWORD>(width);
  const DWORD h = static_cast<DWORD>(height);
  const DWORD maximized = (wp.showCmd == SW_SHOWMAXIMIZED) ? 1u : 0u;
  RegSetValueExW(hkey, L"WinLeft", 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&left), sizeof(left));
  RegSetValueExW(hkey, L"WinTop", 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&top), sizeof(top));
  RegSetValueExW(hkey, L"WinWidth", 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&w), sizeof(w));
  RegSetValueExW(hkey, L"WinHeight", 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&h), sizeof(h));
  RegSetValueExW(hkey, L"WinMax", 0, REG_DWORD,
                 reinterpret_cast<const BYTE*>(&maximized), sizeof(maximized));
  RegCloseKey(hkey);
}

void Win32Window::RestoreSavedPlacement() {
  if (!window_handle_) {
    return;
  }
  HKEY hkey = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\MoyuBooks\\MoyuTavern", 0,
                    KEY_READ, &hkey) != ERROR_SUCCESS) {
    return;
  }
  DWORD left = 0, top = 0, w = 0, h = 0, maximized = 0;
  DWORD sz = sizeof(DWORD);
  bool ok = (RegQueryValueExW(hkey, L"WinLeft", nullptr, nullptr,
                              reinterpret_cast<BYTE*>(&left), &sz) ==
             ERROR_SUCCESS);
  sz = sizeof(DWORD);
  ok = ok && (RegQueryValueExW(hkey, L"WinTop", nullptr, nullptr,
                               reinterpret_cast<BYTE*>(&top), &sz) ==
              ERROR_SUCCESS);
  sz = sizeof(DWORD);
  ok = ok && (RegQueryValueExW(hkey, L"WinWidth", nullptr, nullptr,
                               reinterpret_cast<BYTE*>(&w), &sz) ==
              ERROR_SUCCESS);
  sz = sizeof(DWORD);
  ok = ok && (RegQueryValueExW(hkey, L"WinHeight", nullptr, nullptr,
                               reinterpret_cast<BYTE*>(&h), &sz) ==
              ERROR_SUCCESS);
  sz = sizeof(DWORD);
  RegQueryValueExW(hkey, L"WinMax", nullptr, nullptr,
                   reinterpret_cast<BYTE*>(&maximized), &sz);
  RegCloseKey(hkey);

  if (!ok || w < 640 || h < 480 || w > 7680 || h > 4320) {
    return;
  }
  RECT rc{};
  rc.left = static_cast<LONG>(static_cast<int32_t>(left));
  rc.top = static_cast<LONG>(static_cast<int32_t>(top));
  rc.right = rc.left + static_cast<LONG>(w);
  rc.bottom = rc.top + static_cast<LONG>(h);

  // 确保恢复的窗口至少落在一台当前已连接的显示器上
  if (MonitorFromRect(&rc, MONITOR_DEFAULTTONULL) != nullptr) {
    SetWindowPos(window_handle_, nullptr, rc.left, rc.top,
                 static_cast<int>(w), static_cast<int>(h),
                 SWP_NOZORDER | SWP_NOACTIVATE);
    start_maximized_ = (maximized == 1u);
  }
}
