#ifndef RUNNER_WIN32_WINDOW_H_
#define RUNNER_WIN32_WINDOW_H_

#include <windows.h>
#include <shellapi.h>

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

// A class abstraction for a high DPI-aware Win32 Window. Intended to be
// inherited from by classes that wish to specialize with custom
// rendering and input handling
class Win32Window {
 public:
  struct Point {
    unsigned int x;
    unsigned int y;
    Point(unsigned int x, unsigned int y) : x(x), y(y) {}
  };

  struct Size {
    unsigned int width;
    unsigned int height;
    Size(unsigned int width, unsigned int height)
        : width(width), height(height) {}
  };

  Win32Window();
  virtual ~Win32Window();

  // Creates a win32 window with |title| that is positioned and sized using
  // |origin| and |size|. New windows are created on the default monitor. Window
  // sizes are specified to the OS in physical pixels, hence to ensure a
  // consistent size this function will scale the inputted width and height as
  // as appropriate for the default monitor. The window is invisible until
  // |Show| is called. Returns true if the window was created successfully.
  bool Create(const std::wstring& title, const Point& origin, const Size& size);

  // Show the current window. Returns true if the window was successfully shown.
  bool Show();

  // Release OS resources associated with window.
  void Destroy();

  // Inserts |content| into the window tree.
  void SetChildContent(HWND content);

  // Returns the backing Window handle to enable clients to set icon and other
  // window properties. Returns nullptr if the window has been destroyed.
  HWND GetHandle();

  // If true, closing this window will quit the application.
  void SetQuitOnClose(bool quit_on_close);

  // Return a RECT representing the bounds of the current client area.
  RECT GetClientArea();

  // Toggle or explicitly set borderless fullscreen mode.
  bool ToggleFullscreen();
  bool SetFullscreen(bool fullscreen);
  bool IsFullscreen() const { return is_fullscreen_; }

  // Native custom-titlebar window controls (frameless immersive window).
  bool StartDragging();
  void Minimize();
  bool ToggleMaximize();
  bool IsWindowMaximized() const;
  void CloseWindow();
  bool SetAlwaysOnTop(bool on_top);
  bool IsAlwaysOnTop() const { return is_always_on_top_; }

  // Update host window fallback brush color (RGB) to match Flutter scaffoldBg
  // so fast diagonal stretches / maximize frames never flash black or white.
  void SetBackgroundColor(uint32_t argb) noexcept;

  // Ensure the hosted FlutterView holds Win32 keyboard focus and an active
  // IMM32/TSF IME context (guards Chinese IMEs like Sogou & Microsoft Pinyin).
  bool EnsureChildImeFocus(bool allow_non_foreground = false) noexcept;

  // Pre-credit COM STA refcount on the main UI thread before libmpv Player
  // disposal triggers unbalanced CoUninitialize() in ao_wasapi::hotplug_uninit.
  bool RetainMainThreadComSta(int count = 1) noexcept;

  // Restore saved window bounds and maximized flag from registry if valid.
  void RestoreSavedPlacement();

  // System tray, close-to-tray, auto-start, and global boss-key controls.
  void SetCloseToTray(bool close_to_tray);
  void SetStartHiddenInTray(bool start_hidden);
  bool HideToTray(bool show_first_hint = false);
  bool RestoreFromTray();
  void ForceQuitWindow();
  bool SetBossKeyConfig(bool enabled, const std::string& combo);
  static UINT GetRestoreInstanceMessage() noexcept;
  static bool GetAutoStartEnabled() noexcept;
  static bool SetAutoStartEnabled(bool enabled) noexcept;

 protected:
  // Called whenever maximized / fullscreen / always-on-top window state changes.
  virtual void OnWindowStateChanged() {}
  // Called when a native Win32 border-drag resize begins (WM_SIZING) or ends
  // (WM_EXITSIZEMOVE), allowing Flutter to enter a lightweight GPU fast-path.
  virtual void OnWindowResizeStateChanged(bool /*is_resizing*/) {}
  // Called when boss key / tray hides or restores the window (so Flutter can mute audio).
  virtual void OnBossKeyToggled(bool /*hidden*/) {}
  // Called when local files are dragged & dropped onto the native window.
  virtual void OnFilesDropped(const std::vector<std::string>& /*paths*/) {}
  // Processes and route salient window messages for mouse handling,
  // size change and DPI. Delegates handling of these to member overloads that
  // inheriting classes can handle.
  virtual LRESULT MessageHandler(HWND window,
                                 UINT const message,
                                 WPARAM const wparam,
                                 LPARAM const lparam) noexcept;

  // Called when CreateAndShow is called, allowing subclass window-related
  // setup. Subclasses should return false if setup fails.
  virtual bool OnCreate();

  // Called when Destroy is called.
  virtual void OnDestroy();

 private:
  friend class WindowClassRegistrar;

  // OS callback called by message pump. Handles the WM_NCCREATE message which
  // is passed when the non-client area is being created and enables automatic
  // non-client DPI scaling so that the non-client area automatically
  // responds to changes in DPI. All other messages are handled by
  // MessageHandler.
  static LRESULT CALLBACK WndProc(HWND const window,
                                  UINT const message,
                                  WPARAM const wparam,
                                  LPARAM const lparam) noexcept;

  // Retrieves a class instance pointer for |window|
  static Win32Window* GetThisFromHandle(HWND const window) noexcept;

  // Update the window frame's theme to match the system theme.
  static void UpdateTheme(HWND const window);

  static LRESULT CALLBACK ChildHitTestSubclassProc(
      HWND const window,
      UINT const message,
      WPARAM const wparam,
      LPARAM const lparam,
      UINT_PTR const subclass_id,
      DWORD_PTR const ref_data) noexcept;

  // Hit-test resize border around the frameless window.
  LRESULT HitTestResizeBorder(HWND hwnd, POINT screen_pt) const noexcept;
  void SyncChildContentBounds() noexcept;
  void NotifyWindowStateIfChanged(bool force = false);
  void SaveCurrentPlacement();
  void EnsureTrayIcon() noexcept;
  void RemoveTrayIcon() noexcept;
  void ShowTrayContextMenu() noexcept;
  void HandleDropFiles(HDROP hdrop) noexcept;

  bool quit_on_close_ = false;
  bool close_to_tray_ = false;
  bool force_quit_ = false;
  bool tray_icon_added_ = false;
  bool boss_key_registered_ = false;
  bool hidden_in_tray_ = false;
  bool start_hidden_in_tray_ = false;
  bool tray_balloon_shown_ = false;

  // window handle for top level window.
  HWND window_handle_ = nullptr;

  // window handle for hosted content.
  HWND child_content_ = nullptr;
  bool child_subclassed_ = false;

  bool is_fullscreen_ = false;
  bool is_always_on_top_ = false;
  bool start_maximized_ = false;
  bool in_size_move_ = false;
  bool is_live_resizing_ = false;
  bool has_notified_state_ = false;
  bool last_notified_maximized_ = false;
  bool last_notified_fullscreen_ = false;
  bool last_notified_always_on_top_ = false;
  COLORREF host_bg_color_ = RGB(18, 20, 32);
  HBRUSH host_bg_brush_ = nullptr;
  LONG_PTR saved_style_ = 0;
  LONG_PTR saved_ex_style_ = 0;
  WINDOWPLACEMENT saved_placement_{};
};

#endif  // RUNNER_WIN32_WINDOW_H_
