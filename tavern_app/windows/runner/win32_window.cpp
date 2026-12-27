#include "win32_window.h"

#include <commctrl.h>
#include <cstdint>
#include <dwmapi.h>
#include <flutter_windows.h>
#include <imm.h>
#include <ole2.h>
#include <shellapi.h>
#include <windowsx.h>
#ifdef IsMaximized
#undef IsMaximized
#endif

#include "resource.h"
#include "utils.h"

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

#ifndef IACE_DEFAULT
#define IACE_DEFAULT 0x0010
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";
constexpr UINT_PTR kChildSubclassId = 0x4D54494Du;
constexpr UINT kTrayCallbackMessage = WM_APP + 101;
constexpr UINT kTrayIconUid = 0x4D59u;
constexpr int kBossKeyHotKeyId = 0x4D54;
constexpr UINT_PTR kTrayMenuRestore = 1001;
constexpr UINT_PTR kTrayMenuHide = 1002;
constexpr UINT_PTR kTrayMenuQuit = 1003;
// Undocumented UXTheme non-client painting messages fired during activation /
// focus transitions on WS_CAPTION frameless windows.
constexpr UINT kWmNcUahDrawCaption = 0x00AE;
constexpr UINT kWmNcUahDrawFrame = 0x00AF;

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
    // 省略 CS_HREDRAW | CS_VREDRAW（对齐 Chromium/Electron GPU 窗口规范），
    // 避免拉伸窗口每移动 1px 都触发整窗无效化与额外 WM_PAINT 风暴。
    window_class.style = 0;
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

  // 使用 WS_CLIPCHILDREN 确保宿主窗口重绘绝不覆盖 FLUTTERVIEW 子视图 GPU 表面，
  // 消除放大/还原与快速拖拉边缘时的双层互盖闪烁。
  HWND window = CreateWindow(
      window_class, title.c_str(), WS_OVERLAPPEDWINDOW | WS_CLIPCHILDREN,
      Scale(origin.x, scale_factor), Scale(origin.y, scale_factor),
      Scale(size.width, scale_factor), Scale(size.height, scale_factor),
      nullptr, nullptr, GetModuleHandle(nullptr), this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);
  RestoreSavedPlacement();
  DragAcceptFiles(window, TRUE);

  // 触发 WM_NCCALCSIZE 移除顶部黑色系统标题栏，同时保留 Windows 11 原生圆角与 DWM 阴影
  SetWindowPos(window, nullptr, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                   SWP_FRAMECHANGED);

  return OnCreate();
}

bool Win32Window::Show() {
  if (start_hidden_in_tray_) {
    start_hidden_in_tray_ = false;
    EnsureTrayIcon();
    hidden_in_tray_ = true;
    ShowWindow(window_handle_, SW_HIDE);
    return true;
  }
  const bool shown = ShowWindow(
      window_handle_, start_maximized_ ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL);
  // 显示后再次刷新无边框帧并强制对齐子视图，杜绝初次最大化/还原时的右缘与底缘像素缝隙
  SetWindowPos(window_handle_, nullptr, 0, 0, 0, 0,
               SWP_NOMOVE | SWP_NOSIZE | SWP_NOZORDER | SWP_NOACTIVATE |
                   SWP_FRAMECHANGED);
  SyncChildContentBounds();
  EnsureChildImeFocus(true);
  NotifyWindowStateIfChanged(true);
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
  const UINT restore_msg = GetRestoreInstanceMessage();
  if (restore_msg != 0 && message == restore_msg) {
    RestoreFromTray();
    return 0;
  }

  switch (message) {
    case WM_CLOSE:
      if (close_to_tray_ && !force_quit_) {
        HideToTray(true);
        return 0;
      }
      SaveCurrentPlacement();
      return DefWindowProc(hwnd, message, wparam, lparam);

    case WM_HOTKEY:
      if (static_cast<int>(wparam) == kBossKeyHotKeyId) {
        if (!hidden_in_tray_ && IsWindowVisible(hwnd) && !IsIconic(hwnd)) {
          HideToTray();
        } else {
          RestoreFromTray();
        }
        return 0;
      }
      break;

    case kTrayCallbackMessage:
      if (lparam == WM_LBUTTONUP || lparam == WM_LBUTTONDBLCLK) {
        RestoreFromTray();
        return 0;
      }
      if (lparam == WM_RBUTTONUP || lparam == WM_CONTEXTMENU) {
        ShowTrayContextMenu();
        return 0;
      }
      return 0;

    case WM_COMMAND:
      switch (LOWORD(wparam)) {
        case kTrayMenuRestore:
          RestoreFromTray();
          return 0;
        case kTrayMenuHide:
          HideToTray();
          return 0;
        case kTrayMenuQuit:
          ForceQuitWindow();
          return 0;
      }
      break;

    case WM_DROPFILES:
      HandleDropFiles(reinterpret_cast<HDROP>(wparam));
      return 0;

    case WM_DESTROY:
      SaveCurrentPlacement();
      if (boss_key_registered_) {
        UnregisterHotKey(hwnd, kBossKeyHotKeyId);
        boss_key_registered_ = false;
      }
      RemoveTrayIcon();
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
      // 无边框沉浸式窗口：无论常规态、最大化还是全屏切换瞬间，均直接返回 0 移除原生系统标题栏，
      // 彻底杜绝退出全屏时经典 Win32 白色标题条渗出；非全屏最大化时精准贴齐工作区 rcWork。
      if (!is_fullscreen_ && wparam == TRUE && IsZoomed(hwnd)) {
        auto* params = reinterpret_cast<NCCALCSIZE_PARAMS*>(lparam);
        HMONITOR monitor =
            MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
        MONITORINFO mi{};
        mi.cbSize = sizeof(MONITORINFO);
        if (monitor != nullptr && GetMonitorInfo(monitor, &mi)) {
          params->rgrc[0] = mi.rcWork;
          // 自动隐藏任务栏场景：工作区等于整屏时底边留 1px 以便鼠标唤出任务栏
          if (mi.rcWork.left == mi.rcMonitor.left &&
              mi.rcWork.top == mi.rcMonitor.top &&
              mi.rcWork.right == mi.rcMonitor.right &&
              mi.rcWork.bottom == mi.rcMonitor.bottom) {
            params->rgrc[0].bottom -= 1;
          }
        }
      }
      return 0;
    }

    case WM_NCACTIVATE: {
      // 关键修复（遵循 MSDN / Chromium / Electron 无边框标准）：
      // 必须调用 DefWindowProc 并传入 lparam = -1：
      // 1) lparam = -1 阻止系统重绘经典浅蓝边框与旧红叉按钮（全屏与非全屏统一生效）；
      // 2) 完整保留 Windows 内部激活态更新与 TSF/IMM32（搜狗/微软拼音）激活通知链路，
      //    彻底解决直接 return TRUE 吞掉 WM_NCACTIVATE 导致中文输入法弹不出、只能输入英文的问题。
      if (!IsIconic(hwnd)) {
        return DefWindowProc(hwnd, message, wparam, static_cast<LPARAM>(-1));
      }
      break;
    }

    case WM_NCPAINT: {
      // 禁止系统重绘非客户区，杜绝经典 Win32 标题条与边框残影渗入
      return 0;
    }

    case kWmNcUahDrawCaption:
    case kWmNcUahDrawFrame: {
      // 彻底拦截 Windows UXTheme 在焦点/激活态切换时偷绘经典原生标题栏与边框
      return 0;
    }

    case WM_ERASEBKGND:
      // 宿主窗口已启用 WS_CLIPCHILDREN，擦除由 WM_PAINT 用主题底色笔刷精准填充未覆盖边缘即可，
      // 避免额外背景擦除导致拉伸闪白/闪黑。
      return 1;

    case WM_PAINT: {
      // 仅绘制宿主窗口未被 FLUTTERVIEW 覆盖的极窄边缘（由 WS_CLIPCHILDREN 自动裁切），
      // 在 144Hz 快速拉伸或瞬间最大化期间无缝衔接当前主题底色，彻底杜绝黑边/白边撕裂感。
      PAINTSTRUCT ps{};
      HDC hdc = BeginPaint(hwnd, &ps);
      if (hdc != nullptr) {
        if (!host_bg_brush_) {
          host_bg_brush_ = CreateSolidBrush(host_bg_color_);
        }
        if (host_bg_brush_) {
          FillRect(hdc, &ps.rcPaint, host_bg_brush_);
        }
      }
      EndPaint(hwnd, &ps);
      return 0;
    }

    case WM_ENTERSIZEMOVE:
      in_size_move_ = true;
      return DefWindowProc(hwnd, message, wparam, lparam);

    case WM_SIZING:
      // WM_SIZING 仅在用户拖拽四边/四角缩放时触发（普通拖标题栏移窗不会触发），
      // 第一时间通知 Flutter 切入轻量缩放直通通道，确保 60~120fps 丝滑跟手。
      if (!is_live_resizing_) {
        is_live_resizing_ = true;
        OnWindowResizeStateChanged(true);
      }
      return DefWindowProc(hwnd, message, wparam, lparam);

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
      if (in_size_move_ && !is_live_resizing_ &&
          (wparam == SIZE_RESTORED || wparam == SIZE_MAXIMIZED)) {
        is_live_resizing_ = true;
        OnWindowResizeStateChanged(true);
      }
      SyncChildContentBounds();
      if (wparam == SIZE_RESTORED || wparam == SIZE_MAXIMIZED) {
        EnsureChildImeFocus(false);
      }
      NotifyWindowStateIfChanged();
      return 0;
    }

    case WM_WINDOWPOSCHANGED: {
      // 先交由默认处理派发标准 WM_SIZE/WM_MOVE；仅在尺寸发生变化且非最小化时兜底同步子视图，
      // 避免纯移窗（SWP_NOSIZE）或重复触发带来额外 SetWindowPos 开销。
      const LRESULT res = DefWindowProc(hwnd, message, wparam, lparam);
      const auto* wp = reinterpret_cast<const WINDOWPOS*>(lparam);
      if (wp != nullptr && (wp->flags & SWP_NOSIZE) == 0 && !IsIconic(hwnd)) {
        SyncChildContentBounds();
      }
      return res;
    }

    case WM_ACTIVATE: {
      if (LOWORD(wparam) != WA_INACTIVE) {
        // 窗口激活且未最小化时直接把焦点与 IME 上下文交给 FlutterView 子窗口，
        // 避免先经由 DefWindowProc(WM_ACTIVATE) 把焦点弹到父窗口再于 WM_SETFOCUS 中重入跳转，
        // 彻底杜绝 TSF / 搜狗输入法上下文在嵌套焦点切换中失步。
        if (HIWORD(wparam) == 0 && !IsIconic(hwnd)) {
          EnsureChildImeFocus(true);
        }
        return 0;
      }
      // 窗口失焦（WA_INACTIVE）交由默认处理，绝不抢占其他程序焦点
      return DefWindowProc(hwnd, message, wparam, lparam);
    }

    case WM_SETFOCUS:
      // 若系统直接把键盘焦点落到顶层宿主窗口，立即转发给 FlutterView 并守护 IME 上下文
      EnsureChildImeFocus(true);
      return 0;

    case WM_EXITSIZEMOVE:
      in_size_move_ = false;
      if (is_live_resizing_) {
        is_live_resizing_ = false;
        OnWindowResizeStateChanged(false);
      }
      SaveCurrentPlacement();
      // 拖动自定义无边框标题栏或缩放窗口结束后，立刻恢复 FlutterView 键盘焦点与 IME 上下文
      EnsureChildImeFocus(false);
      return 0;

    case WM_CAPTURECHANGED: {
      const LRESULT res = DefWindowProc(hwnd, message, wparam, lparam);
      // 单击自定义标题栏未进入拖动即松开时未必触发 WM_EXITSIZEMOVE，此处兜底守护子视图输入焦点
      if (lparam == 0) {
        EnsureChildImeFocus(false);
      }
      return res;
    }

    case WM_GETMINMAXINFO: {
      UINT dpi = FlutterDesktopGetDpiForHWND(hwnd);
      double scale_factor = dpi > 0 ? dpi / 96.0 : 1.0;
      auto* mmi = reinterpret_cast<MINMAXINFO*>(lparam);
      mmi->ptMinTrackSize.x = Scale(800, scale_factor);
      mmi->ptMinTrackSize.y = Scale(560, scale_factor);
      HMONITOR monitor = MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST);
      MONITORINFO mi{};
      mi.cbSize = sizeof(MONITORINFO);
      if (monitor != nullptr && GetMonitorInfo(monitor, &mi)) {
        mmi->ptMaxPosition.x = mi.rcWork.left - mi.rcMonitor.left;
        mmi->ptMaxPosition.y = mi.rcWork.top - mi.rcMonitor.top;
        mmi->ptMaxSize.x = mi.rcWork.right - mi.rcWork.left;
        mmi->ptMaxSize.y = mi.rcWork.bottom - mi.rcWork.top;
      }
      return 0;
    }

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  if (child_content_ != nullptr && child_subclassed_) {
    RemoveWindowSubclass(child_content_, ChildHitTestSubclassProc,
                         kChildSubclassId);
    child_subclassed_ = false;
  }
  child_content_ = nullptr;

  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (host_bg_brush_) {
    DeleteObject(host_bg_brush_);
    host_bg_brush_ = nullptr;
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

void Win32Window::SetBackgroundColor(uint32_t argb) noexcept {
  const BYTE r = static_cast<BYTE>((argb >> 16) & 0xFFu);
  const BYTE g = static_cast<BYTE>((argb >> 8) & 0xFFu);
  const BYTE b = static_cast<BYTE>(argb & 0xFFu);
  const COLORREF next_color = RGB(r, g, b);
  if (next_color == host_bg_color_ && host_bg_brush_ != nullptr) {
    return;
  }
  host_bg_color_ = next_color;
  if (host_bg_brush_ != nullptr) {
    DeleteObject(host_bg_brush_);
    host_bg_brush_ = nullptr;
  }
  host_bg_brush_ = CreateSolidBrush(host_bg_color_);
}

bool Win32Window::RetainMainThreadComSta(int count) noexcept {
  if (count < 1) {
    count = 1;
  }
  if (count > 8) {
    count = 8;
  }
  bool ok = true;
  for (int i = 0; i < count; ++i) {
    const HRESULT hr = ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (FAILED(hr)) {
      ok = false;
    }
  }
  return ok;
}

bool Win32Window::EnsureChildImeFocus(bool allow_non_foreground) noexcept {
  if (!window_handle_ || !child_content_ || !IsWindow(child_content_) ||
      IsIconic(window_handle_)) {
    return false;
  }
  // 兜底守护主 UI 线程 COM STA：若意外被第三方 DLL 扣穿归零则立刻重建 STA，
  // 保障 TSF/IMM32（搜狗/微软拼音）可用。
  APTTYPE apt_type = APTTYPE_CURRENT;
  APTTYPEQUALIFIER apt_qualifier = APTTYPEQUALIFIER_NONE;
  if (::CoGetApartmentType(&apt_type, &apt_qualifier) == CO_E_NOTINITIALIZED) {
    if (FAILED(::OleInitialize(nullptr))) {
      ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    }
    RetainMainThreadComSta(8);
  }
  // 守护 FlutterView 的 IMM32/TSF 默认输入法上下文：若被意外分离则立即重新绑定
  HIMC himc = ImmGetContext(child_content_);
  if (himc == nullptr) {
    ImmAssociateContextEx(child_content_, nullptr, IACE_DEFAULT);
  } else {
    ImmReleaseContext(child_content_, himc);
  }
  if (!allow_non_foreground && GetForegroundWindow() != window_handle_) {
    return GetFocus() == child_content_;
  }
  if (GetFocus() != child_content_) {
    SetFocus(child_content_);
  }
  return GetFocus() == child_content_;
}

LRESULT CALLBACK Win32Window::ChildHitTestSubclassProc(
    HWND const window,
    UINT const message,
    WPARAM const wparam,
    LPARAM const lparam,
    UINT_PTR const subclass_id,
    DWORD_PTR const ref_data) noexcept {
  auto* host = reinterpret_cast<Win32Window*>(ref_data);
  if (message == WM_NCDESTROY) {
    RemoveWindowSubclass(window, ChildHitTestSubclassProc, subclass_id);
    if (host != nullptr) {
      host->child_subclassed_ = false;
    }
    return DefSubclassProc(window, message, wparam, lparam);
  }
  if (host != nullptr &&
      (message == WM_LBUTTONDOWN || message == WM_RBUTTONDOWN ||
       message == WM_POINTERDOWN)) {
    host->EnsureChildImeFocus(true);
  }
  if (host != nullptr && message == WM_DROPFILES) {
    host->HandleDropFiles(reinterpret_cast<HDROP>(wparam));
    return 0;
  }
  if (host != nullptr && message == WM_NCHITTEST && host->window_handle_ &&
      !host->is_fullscreen_ && !IsZoomed(host->window_handle_)) {
    const POINT pt = {GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam)};
    if (host->HitTestResizeBorder(host->window_handle_, pt) != HTCLIENT) {
      return HTTRANSPARENT;
    }
  }
  return DefSubclassProc(window, message, wparam, lparam);
}

void Win32Window::SyncChildContentBounds() noexcept {
  if (!window_handle_ || !child_content_) {
    return;
  }
  RECT rect = GetClientArea();
  const int width = rect.right - rect.left;
  const int height = rect.bottom - rect.top;
  if (width <= 0 || height <= 0) {
    return;
  }
  RECT child_rect{};
  if (GetWindowRect(child_content_, &child_rect)) {
    POINT tl = {child_rect.left, child_rect.top};
    POINT br = {child_rect.right, child_rect.bottom};
    ScreenToClient(window_handle_, &tl);
    ScreenToClient(window_handle_, &br);
    if (tl.x == rect.left && tl.y == rect.top &&
        (br.x - tl.x) == width && (br.y - tl.y) == height) {
      return;
    }
  }
  // 使用 SWP_NOCOPYBITS 防止拖动/缩放窗口时 Windows 将旧帧像素位图残影“带出”到新边缘
  SetWindowPos(child_content_, nullptr, rect.left, rect.top, width, height,
               SWP_NOZORDER | SWP_NOACTIVATE | SWP_NOCOPYBITS);
}

void Win32Window::NotifyWindowStateIfChanged(bool force) {
  const bool cur_max = IsWindowMaximized();
  const bool cur_full = is_fullscreen_;
  const bool cur_top = is_always_on_top_;
  if (!force && has_notified_state_ && cur_max == last_notified_maximized_ &&
      cur_full == last_notified_fullscreen_ &&
      cur_top == last_notified_always_on_top_) {
    return;
  }
  has_notified_state_ = true;
  last_notified_maximized_ = cur_max;
  last_notified_fullscreen_ = cur_full;
  last_notified_always_on_top_ = cur_top;
  OnWindowStateChanged();
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  // 使用 Win32 标准安全子类化链 SetWindowSubclass，绝不破坏输入法(TSF/搜狗)或插件挂接的 WndProc 链
  child_subclassed_ =
      SetWindowSubclass(content, ChildHitTestSubclassProc, kChildSubclassId,
                        reinterpret_cast<DWORD_PTR>(this)) != FALSE;
  DragAcceptFiles(content, TRUE);
  SyncChildContentBounds();
  EnsureChildImeFocus(true);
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
  POINT pt{};
  GetCursorPos(&pt);
  ReleaseCapture();
  // PostMessage + 真实屏幕光标坐标：绝不阻塞 Flutter MethodChannel 线程，
  // 让 Windows 以 0ms 延迟原生启动丝滑拖窗与 Aero Snap 分屏贴靠。
  PostMessage(window_handle_, WM_NCLBUTTONDOWN, HTCAPTION,
              MAKELPARAM(pt.x, pt.y));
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
  SyncChildContentBounds();
  EnsureChildImeFocus(false);
  NotifyWindowStateIfChanged();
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
  NotifyWindowStateIfChanged();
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
    saved_style_ = GetWindowLongPtr(window_handle_, GWL_STYLE);
    saved_ex_style_ = GetWindowLongPtr(window_handle_, GWL_EXSTYLE);

    MONITORINFO mi{};
    mi.cbSize = sizeof(MONITORINFO);
    HMONITOR monitor =
        MonitorFromWindow(window_handle_, MONITOR_DEFAULTTONEAREST);
    if (GetMonitorInfo(monitor, &mi)) {
      // 必须先置 is_fullscreen_ = true 再触发 SetWindowPos(SWP_FRAMECHANGED)，
      // 防止最大化状态下进全屏时 WM_NCCALCSIZE 误按 rcWork 裁剪底栏。
      is_fullscreen_ = true;
      SetWindowLongPtr(
          window_handle_, GWL_STYLE,
          saved_style_ & ~static_cast<LONG_PTR>(
                             WS_CAPTION | WS_THICKFRAME | WS_MINIMIZEBOX |
                             WS_MAXIMIZEBOX | WS_SYSMENU));
      SetWindowLongPtr(
          window_handle_, GWL_EXSTYLE,
          saved_ex_style_ &
              ~static_cast<LONG_PTR>(WS_EX_DLGMODALFRAME | WS_EX_WINDOWEDGE |
                                     WS_EX_CLIENTEDGE | WS_EX_STATICEDGE));
      const DWORD no_round = 1;  // DWMWCP_DONOTROUND
      DwmSetWindowAttribute(window_handle_, DWMWA_WINDOW_CORNER_PREFERENCE,
                            &no_round, sizeof(no_round));
      SetWindowPos(
          window_handle_, HWND_TOP, mi.rcMonitor.left, mi.rcMonitor.top,
          mi.rcMonitor.right - mi.rcMonitor.left,
          mi.rcMonitor.bottom - mi.rcMonitor.top,
          SWP_NOOWNERZORDER | SWP_FRAMECHANGED);
    }
  } else {
    // 关键修复：必须先将 is_fullscreen_ 置回 false，再恢复样式、窗口位置与 DWM 无边框属性，
    // 防止 SetWindowPlacement / SWP_FRAMECHANGED 同步派发 WM_NCCALCSIZE 时弹出经典 Win32 标题栏。
    is_fullscreen_ = false;
    if (saved_style_ != 0) {
      SetWindowLongPtr(window_handle_, GWL_STYLE, saved_style_);
    }
    SetWindowLongPtr(window_handle_, GWL_EXSTYLE, saved_ex_style_);
    SetWindowPlacement(window_handle_, &saved_placement_);
    UpdateTheme(window_handle_);
    SetWindowPos(window_handle_, is_always_on_top_ ? HWND_TOPMOST : HWND_NOTOPMOST,
                 0, 0, 0, 0,
                 SWP_NOMOVE | SWP_NOSIZE | SWP_NOOWNERZORDER |
                     SWP_FRAMECHANGED);
  }
  SyncChildContentBounds();
  EnsureChildImeFocus(false);
  NotifyWindowStateIfChanged();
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

void Win32Window::EnsureTrayIcon() noexcept {
  if (!window_handle_ || tray_icon_added_) {
    return;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = window_handle_;
  nid.uID = kTrayIconUid;
  nid.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
  nid.uCallbackMessage = kTrayCallbackMessage;
  nid.hIcon = LoadIcon(GetModuleHandle(nullptr), MAKEINTRESOURCE(IDI_APP_ICON));
  wcsncpy_s(nid.szTip, L"墨屿酒馆 · 点击唤起 / 右键菜单", _TRUNCATE);
  if (Shell_NotifyIconW(NIM_ADD, &nid)) {
    tray_icon_added_ = true;
  }
}

void Win32Window::RemoveTrayIcon() noexcept {
  if (!tray_icon_added_ || !window_handle_) {
    tray_icon_added_ = false;
    return;
  }
  NOTIFYICONDATAW nid{};
  nid.cbSize = sizeof(NOTIFYICONDATAW);
  nid.hWnd = window_handle_;
  nid.uID = kTrayIconUid;
  Shell_NotifyIconW(NIM_DELETE, &nid);
  tray_icon_added_ = false;
}

void Win32Window::ShowTrayContextMenu() noexcept {
  if (!window_handle_) {
    return;
  }
  HMENU menu = CreatePopupMenu();
  if (!menu) {
    return;
  }
  AppendMenuW(menu, MF_STRING, kTrayMenuRestore, L"显示墨屿酒馆");
  AppendMenuW(menu, MF_STRING, kTrayMenuHide, L"隐身至托盘 (老板键)");
  AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
  AppendMenuW(menu, MF_STRING, kTrayMenuQuit, L"彻底退出墨屿酒馆");
  POINT pt{};
  GetCursorPos(&pt);
  SetForegroundWindow(window_handle_);
  TrackPopupMenu(menu, TPM_RIGHTBUTTON | TPM_BOTTOMALIGN | TPM_LEFTALIGN, pt.x,
                 pt.y, 0, window_handle_, nullptr);
  PostMessage(window_handle_, WM_NULL, 0, 0);
  DestroyMenu(menu);
}

void Win32Window::SetCloseToTray(bool close_to_tray) {
  close_to_tray_ = close_to_tray;
  if (close_to_tray_) {
    EnsureTrayIcon();
  }
}

void Win32Window::SetStartHiddenInTray(bool start_hidden) {
  start_hidden_in_tray_ = start_hidden;
}

UINT Win32Window::GetRestoreInstanceMessage() noexcept {
  static const UINT kMsg =
      RegisterWindowMessageW(L"MoyuTavern.RestoreExistingWindow");
  return kMsg;
}

bool Win32Window::GetAutoStartEnabled() noexcept {
  HKEY hkey = nullptr;
  if (RegOpenKeyExW(
          HKEY_CURRENT_USER,
          L"Software\\Microsoft\\Windows\\CurrentVersion\\Run", 0, KEY_READ,
          &hkey) != ERROR_SUCCESS) {
    return false;
  }
  DWORD type = 0;
  DWORD size = 0;
  const LONG rc =
      RegQueryValueExW(hkey, L"MoyuTavern", nullptr, &type, nullptr, &size);
  RegCloseKey(hkey);
  return rc == ERROR_SUCCESS &&
         (type == REG_SZ || type == REG_EXPAND_SZ) && size > sizeof(wchar_t);
}

bool Win32Window::SetAutoStartEnabled(bool enabled) noexcept {
  HKEY hkey = nullptr;
  if (RegCreateKeyExW(
          HKEY_CURRENT_USER,
          L"Software\\Microsoft\\Windows\\CurrentVersion\\Run", 0, nullptr, 0,
          KEY_WRITE, nullptr, &hkey, nullptr) != ERROR_SUCCESS) {
    return false;
  }
  bool ok = false;
  if (!enabled) {
    const LONG rc = RegDeleteValueW(hkey, L"MoyuTavern");
    ok = (rc == ERROR_SUCCESS || rc == ERROR_FILE_NOT_FOUND);
  } else {
    wchar_t exe_path[MAX_PATH] = {};
    const DWORD len = GetModuleFileNameW(nullptr, exe_path, MAX_PATH);
    if (len > 0 && len < MAX_PATH) {
      std::wstring cmd = L"\"";
      cmd += exe_path;
      cmd += L"\" --minimized";
      const DWORD bytes =
          static_cast<DWORD>((cmd.size() + 1) * sizeof(wchar_t));
      ok = (RegSetValueExW(
                hkey, L"MoyuTavern", 0, REG_SZ,
                reinterpret_cast<const BYTE*>(cmd.c_str()),
                bytes) == ERROR_SUCCESS);
    }
  }
  RegCloseKey(hkey);
  return ok;
}

bool Win32Window::HideToTray(bool show_first_hint) {
  if (!window_handle_) {
    return false;
  }
  SaveCurrentPlacement();
  EnsureTrayIcon();
  hidden_in_tray_ = true;
  ShowWindow(window_handle_, SW_HIDE);
  if (show_first_hint && tray_icon_added_ && !tray_balloon_shown_) {
    tray_balloon_shown_ = true;
    NOTIFYICONDATAW nid{};
    nid.cbSize = sizeof(NOTIFYICONDATAW);
    nid.hWnd = window_handle_;
    nid.uID = kTrayIconUid;
    nid.uFlags = NIF_INFO;
    nid.dwInfoFlags = NIIF_INFO;
    wcsncpy_s(nid.szInfoTitle, L"墨屿酒馆已最小化到托盘", _TRUNCATE);
    wcsncpy_s(nid.szInfo,
              L"后台对话与本机订阅持续在线，点击托盘图标即可恢复窗口，右键可彻底退出。",
              _TRUNCATE);
    Shell_NotifyIconW(NIM_MODIFY, &nid);
  }
  OnBossKeyToggled(true);
  return true;
}

bool Win32Window::RestoreFromTray() {
  if (!window_handle_) {
    return false;
  }
  hidden_in_tray_ = false;
  ShowWindow(window_handle_, IsIconic(window_handle_) ? SW_RESTORE : SW_SHOW);
  SetForegroundWindow(window_handle_);
  SyncChildContentBounds();
  EnsureChildImeFocus(true);
  OnBossKeyToggled(false);
  return true;
}

void Win32Window::ForceQuitWindow() {
  force_quit_ = true;
  if (window_handle_) {
    PostMessage(window_handle_, WM_CLOSE, 0, 0);
  }
}

bool Win32Window::SetBossKeyConfig(bool enabled, const std::string& combo) {
  if (!window_handle_) {
    return false;
  }
  if (boss_key_registered_) {
    UnregisterHotKey(window_handle_, kBossKeyHotKeyId);
    boss_key_registered_ = false;
  }
  if (!enabled) {
    return true;
  }
  UINT mods = MOD_ALT | MOD_NOREPEAT;
  UINT vk = VK_OEM_3;  // Alt + ~
  if (combo == "ctrl+shift+h") {
    mods = MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT;
    vk = 'H';
  } else if (combo == "alt+q") {
    mods = MOD_ALT | MOD_NOREPEAT;
    vk = 'Q';
  }
  if (RegisterHotKey(window_handle_, kBossKeyHotKeyId, mods, vk)) {
    boss_key_registered_ = true;
    EnsureTrayIcon();
    return true;
  }
  return false;
}

void Win32Window::HandleDropFiles(HDROP hdrop) noexcept {
  if (!hdrop) {
    return;
  }
  std::vector<std::string> paths;
  const UINT count = DragQueryFileW(hdrop, 0xFFFFFFFFu, nullptr, 0);
  for (UINT i = 0; i < count && i < 16; ++i) {
    const UINT len = DragQueryFileW(hdrop, i, nullptr, 0);
    if (len == 0) {
      continue;
    }
    std::wstring buf(len + 1, L'\0');
    if (DragQueryFileW(hdrop, i, buf.data(), len + 1) > 0) {
      buf.resize(len);
      const std::string utf8 = Utf8FromUtf16(buf.c_str());
      if (!utf8.empty()) {
        paths.push_back(utf8);
      }
    }
  }
  DragFinish(hdrop);
  if (!paths.empty()) {
    OnFilesDropped(paths);
  }
}
