// Windows 原生窗口控制：给自定义标题栏右上角三个点用。
// 只用 dart:ffi 调 user32，不引入额外依赖；非 Windows 平台全部空操作。
library;

import 'dart:ffi';
import 'dart:io';

typedef _GetForegroundWindowC = IntPtr Function();
typedef _GetForegroundWindowDart = int Function();
typedef _ShowWindowC = Int32 Function(IntPtr hWnd, Int32 nCmdShow);
typedef _ShowWindowDart = int Function(int hWnd, int nCmdShow);
typedef _IsZoomedC = Int32 Function(IntPtr hWnd);
typedef _IsZoomedDart = int Function(int hWnd);
typedef _PostMessageC = Int32 Function(
  IntPtr hWnd,
  Uint32 msg,
  IntPtr wParam,
  IntPtr lParam,
);
typedef _PostMessageDart = int Function(
  int hWnd,
  int msg,
  int wParam,
  int lParam,
);

class Win32Window {
  Win32Window._();

  static final DynamicLibrary? _lib = Platform.isWindows
      ? DynamicLibrary.open('user32.dll')
      : null;

  static int _hwnd() {
    final lib = _lib;
    if (lib == null) return 0;
    return lib.lookupFunction<_GetForegroundWindowC, _GetForegroundWindowDart>(
      'GetForegroundWindow',
    )();
  }

  static void _show(int cmd) {
    final lib = _lib;
    if (lib == null) return;
    final h = _hwnd();
    if (h == 0) return;
    lib.lookupFunction<_ShowWindowC, _ShowWindowDart>('ShowWindow')(h, cmd);
  }

  /// SW_MINIMIZE = 6
  static void minimize() {
    try {
      _show(6);
    } catch (_) {}
  }

  /// SW_MAXIMIZE = 3 / SW_RESTORE = 9
  static void toggleMaximize() {
    try {
      final lib = _lib;
      if (lib == null) return;
      final h = _hwnd();
      if (h == 0) return;
      final zoomed = lib.lookupFunction<_IsZoomedC, _IsZoomedDart>('IsZoomed')(
        h,
      );
      _show(zoomed != 0 ? 9 : 3);
    } catch (_) {}
  }

  /// WM_CLOSE = 0x0010
  static void close() {
    try {
      final lib = _lib;
      if (lib == null) return;
      final h = _hwnd();
      if (h == 0) return;
      lib.lookupFunction<_PostMessageC, _PostMessageDart>('PostMessageW')(
        h,
        0x0010,
        0,
        0,
      );
    } catch (_) {}
  }
}
