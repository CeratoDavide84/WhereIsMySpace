#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  ::SetErrorMode(::GetErrorMode() | SEM_FAILCRITICALERRORS);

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
  Win32Window::Point origin(50, 50);
  Win32Window::Size size(1180, 760);
  if (!window.Create(L"Where Is My Space?", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    // Alt+Left is a system-key message on Windows. Route it to the Explorer
    // view when it belongs to this window, leaving modal dialogs untouched.
    const HWND app_window = window.GetHandle();
    if (msg.message == WM_SYSKEYDOWN && msg.wParam == VK_LEFT &&
        (msg.lParam & (1L << 29)) != 0 &&
        (::GetKeyState(VK_CONTROL) >= 0 && ::GetKeyState(VK_SHIFT) >= 0) &&
        (msg.hwnd == app_window || ::IsChild(app_window, msg.hwnd))) {
      if ((msg.lParam & (1L << 30)) == 0) {
        window.NavigateToParentFolder();
      }
      continue;
    }
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
