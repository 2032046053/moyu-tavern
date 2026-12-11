#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <chrono>
#include <thread>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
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
  ::CoUninitialize();
  std::thread([]() {
    std::this_thread::sleep_for(std::chrono::milliseconds(1800));
    ::TerminateProcess(::GetCurrentProcess(), EXIT_SUCCESS);
  }).detach();
  return EXIT_SUCCESS;
}
