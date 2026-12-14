#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <ole2.h>

#include <chrono>
#include <thread>

#include "flutter_window.h"
#include "utils.h"

// Request discrete/high-performance GPU on dual-GPU Windows systems
// (NVIDIA Optimus & AMD Switchable Graphics).
extern "C" {
__declspec(dllexport) DWORD NvOptimusEnablement = 0x00000001;
__declspec(dllexport) int AmdPowerXpressRequestHighPerformance = 1;
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Single-instance guard: if Moyu Tavern is already running (even hidden in
  // the system tray), restore and focus the existing window instead of spawning
  // a duplicate process that would collide on the global boss-key hotkey.
  HANDLE single_instance_mutex = ::CreateMutexW(
      nullptr, TRUE, L"Local\\MoyuTavernDesktopSingleInstance");
  if (single_instance_mutex != nullptr &&
      ::GetLastError() == ERROR_ALREADY_EXISTS) {
    const UINT restore_msg = Win32Window::GetRestoreInstanceMessage();
    if (restore_msg != 0) {
      ::PostMessageW(HWND_BROADCAST, restore_msg, 0, 0);
    }
    ::CloseHandle(single_instance_mutex);
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize full OLE/COM STA on the main UI thread (aligned with Chrome /
  // Telegram / Explorer so TSF & IMM32 Chinese IMEs like Sogou and Microsoft
  // Pinyin operate in a healthy STA).
  // Additionally pre-credit a 32-ref STA cushion to protect against older
  // libmpv-2.dll builds (pre-mpv commit 4dfee616, bundled by media_kit) whose
  // ao_wasapi::hotplug_uninit() unconditionally calls CoUninitialize() on the
  // main UI thread during mpv_terminate_destroy(), which otherwise drains
  // cComInits to 0 and permanently kills Chinese IMEs.
  constexpr int kComStaGuardCushion = 32;
  const HRESULT ole_hr = ::OleInitialize(nullptr);
  if (FAILED(ole_hr)) {
    ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  }
  for (int i = 0; i < kComStaGuardCushion; ++i) {
    ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  }

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();
  bool start_minimized = false;
  for (const auto& arg : command_line_arguments) {
    if (arg == "--minimized" || arg == "--tray") {
      start_minimized = true;
      break;
    }
  }

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  if (start_minimized) {
    window.SetStartHiddenInTray(true);
  }
  RECT work_area{};
  ::SystemParametersInfo(SPI_GETWORKAREA, 0, &work_area, 0);
  const UINT sys_dpi = ::GetDpiForSystem();
  const double scale = sys_dpi > 0 ? (sys_dpi / 96.0) : 1.0;
  const int work_w = static_cast<int>((work_area.right - work_area.left) / scale);
  const int work_h = static_cast<int>((work_area.bottom - work_area.top) / scale);
  const int win_w = (work_w > 1360) ? 1280 : (work_w > 960 ? work_w - 80 : 960);
  const int win_h = (work_h > 880) ? 800 : (work_h > 680 ? work_h - 80 : 640);
  const int origin_x = static_cast<int>(work_area.left / scale) + (work_w - win_w) / 2;
  const int origin_y = static_cast<int>(work_area.top / scale) + (work_h - win_h) / 2;
  Win32Window::Point origin(origin_x > 0 ? origin_x : 40,
                            origin_y > 0 ? origin_y : 40);
  Win32Window::Size size(win_w, win_h);
  // 使用纯 ASCII Unicode 转义（墨屿酒馆 · Moyu Tavern），避免英文系统代码页下 MSVC 编译乱码
  if (!window.Create(L"\u58A8\u5C7F\u9152\u9986 \u00B7 Moyu Tavern", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  // 主消息循环退出后显式释放窗口与 Flutter 引擎；同时挂接 1.8s 守护看门狗，
  // 防止第三方音视频 DLL（如 libmpv）在 DllMain 卸载阶段死锁导致后台僵尸进程持续占用 CPU/内存。
  window.Destroy();
  if (single_instance_mutex != nullptr) {
    ::ReleaseMutex(single_instance_mutex);
    ::CloseHandle(single_instance_mutex);
    single_instance_mutex = nullptr;
  }
  if (SUCCEEDED(ole_hr)) {
    ::OleUninitialize();
  } else {
    ::CoUninitialize();
  }
  std::thread([]() {
    std::this_thread::sleep_for(std::chrono::milliseconds(1800));
    ::TerminateProcess(::GetCurrentProcess(), EXIT_SUCCESS);
  }).detach();
  return EXIT_SUCCESS;
}
