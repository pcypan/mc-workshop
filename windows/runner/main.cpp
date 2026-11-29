#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include "flutter_window.h"
#include "utils.h"

namespace {

// Must match kAppMutexName in lib/core/instance_guard.dart: the C++ early
// check, the Dart file-lock fallback and the installer AppMutex share it.
constexpr wchar_t kSingleInstanceMutex[] =
    L"McLocalizer_SingleInstance_8E7C1B4A-2F5D-4A6B-9C3E-1B2C3D4E5F6A";
constexpr wchar_t kWindowTitle[] = L"MC \u6a21\u7ec4\u5de5\u574a";

// Bring the running instance's window to front. This process has not created
// its own window yet, so the first visible window with our title belongs to
// the other instance (no need to filter self like the Dart fallback does).
void FocusRunningWindow() {
  HWND after = nullptr;
  for (int i = 0; i < 32; ++i) {
    HWND hwnd = ::FindWindowExW(nullptr, after, nullptr, kWindowTitle);
    if (hwnd == nullptr) break;
    if (::IsWindowVisible(hwnd)) {
      ::ShowWindow(hwnd, SW_RESTORE);  // SetForegroundWindow fails if minimized
      ::SetForegroundWindow(hwnd);
      return;
    }
    after = hwnd;
  }
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Single-instance early check: must run before creating the Flutter window.
  // In C++ it is safe to read GetLastError right after CreateMutexW; the Dart
  // FFI fallback uses a file lock precisely because the engine can issue other
  // Win32 calls between FFI calls and clobber the thread error code.
  // On collision, focus the existing window only: no second window, no Dart.
  HANDLE instance_mutex = ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutex);
  const DWORD mutex_error = ::GetLastError();  // read immediately after call
  if (instance_mutex != nullptr && mutex_error == ERROR_ALREADY_EXISTS) {
    FocusRunningWindow();
    return EXIT_SUCCESS;
  }
  // Handle is intentionally never closed: OS releases it at process exit.
  // The rejected second instance returns without ownership, so it cannot
  // release the first instance's lock.

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"MC \u6a21\u7ec4\u5de5\u574a", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
