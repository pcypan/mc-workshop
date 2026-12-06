// 单实例守卫（纯 dart:io / dart:ffi，不依赖 Flutter，便于纯 Dart 单测）。
//
// 设计要点（豆包第五次复测优化版的 P0/P1 修正）：
// 1. 判定用 %TEMP% 文件排他锁，不用 GetLastError()==183 —— Flutter 引擎
//    会在两次 FFI 调用之间插入别的 Win32 调用，冲掉线程局部错误码，
//    实测拿不到 ERROR_ALREADY_EXISTS。
// 2. 锁是**可选保护**：只有「锁确实被别的实例占用」才拒绝启动。
//    %TEMP% 不可写、被安全软件拦截、磁盘满、路径异常等一律降级放行，
//    绝不能因为单实例检测失败就让软件完全打不开（旧版没有这个失败模式）。
// 3. 命名互斥体只给 Inno Setup 的 AppMutex 用，且**只在拿锁成功后创建**：
//    被拒绝的第二实例不持有它，避免阻塞弹框期间挡住安装/卸载。
import 'dart:ffi';
import 'dart:io';

import 'package:win32/win32.dart' as win32;

/// 与 build_installer.iss 的 AppMutex 完全一致（纯 ASCII，避免脚本编码歧义）。
const String kAppMutexName =
    'McLocalizer_SingleInstance_8E7C1B4A-2F5D-4A6B-9C3E-1B2C3D4E5F6A';

/// 单实例锁文件名；放在 %TEMP%，进程崩溃/强杀时由系统释放，不留死锁。
const String kInstanceLockFileName = 'mc_localizer_single_instance.lock';

/// windows/runner/main.cpp 里 window.Create 使用的窗口标题。
/// 注意：C++ 层创建窗口时就已经用了这个标题，所以第二实例自己的
/// runner 窗口也会匹配；置前时必须再用 IsWindowVisible 过滤掉它。
const String kAppWindowTitle = 'MC 汉化启动器';

/// 持有到进程结束的锁。全局引用，避免 GC 回收导致文件关闭、锁提前释放。
RandomAccessFile? _instanceLockFile;

String defaultInstanceLockPath() =>
    '${Directory.systemTemp.path}${Platform.pathSeparator}'
    '$kInstanceLockFileName';

/// 只有「锁被占用」这一类异常才代表已有实例，其它异常一律降级放行。
/// Windows 实测：FileSystemException / osError.errorCode == 33
/// (ERROR_LOCK_VIOLATION)，message = 'lock failed'；32 是共享冲突。
/// 其它平台 errno 不定，退而用明确的 'lock' 字样兜底。
bool _isLockContention(Object error) {
  if (error is! FileSystemException) return false;
  final code = error.osError?.errorCode;
  if (code == 33 || code == 32) return true;
  return error.message.toLowerCase().contains('lock');
}

/// 返回 true 表示「本实例可以继续启动」，false 表示「已有实例在运行」。
///
/// [lockFilePath] 仅供测试注入自定义路径；生产走 [defaultInstanceLockPath]。
/// 注意：这里刻意**不往锁文件写内容**。Dart 在 Windows 上 FileMode.write /
/// writeOnly 都会截断文件，第二实例的 openSync 会抹掉第一实例写入的
/// 排障信息；保持 0 字节占位反而最可靠。
bool acquireInstanceLock({String? lockFilePath}) {
  final path = lockFilePath ?? defaultInstanceLockPath();
  RandomAccessFile raf;
  try {
    raf = File(path).openSync(mode: FileMode.write);
  } catch (_) {
    // P0-1：单实例只是可选保护。%TEMP% 不可写/权限不足/磁盘满/路径异常
    // 时降级放行，可用性优先于防双开。
    return true;
  }
  try {
    raf.lockSync(FileLock.exclusive);
  } catch (error) {
    try {
      raf.closeSync();
    } catch (_) {}
    // 只有明确的锁占用判为第二实例；其它异常同样降级放行，
    // 保证「检测失败」永远不会演变成「软件打不开」。
    return !_isLockContention(error);
  }
  _instanceLockFile = raf;
  return true;
}

/// 显式释放锁（测试用；生产由进程退出时系统自动释放）。
void releaseInstanceLock() {
  final raf = _instanceLockFile;
  _instanceLockFile = null;
  if (raf == null) return;
  try {
    raf.unlockSync();
  } catch (_) {}
  try {
    raf.closeSync();
  } catch (_) {}
}

// ---------------------------------------------------------------------------
// Win32 FFI：命名互斥体 / 窗口置前 / 提示框
// ---------------------------------------------------------------------------

typedef _CreateMutexWNative =
    IntPtr Function(
      Pointer<Void> lpMutexAttributes,
      Int32 bInitialOwner,
      win32.LPWSTR lpName,
    );
typedef _CreateMutexWDart =
    int Function(
      Pointer<Void> lpMutexAttributes,
      int bInitialOwner,
      win32.LPWSTR lpName,
    );

/// 仅 Windows：创建随进程存活的命名互斥体，供安装器/卸载器检测「程序正在运行」。
/// 句柄不 CloseHandle，进程退出时由系统自动释放；失败静默忽略。
/// **调用方必须只在 acquireInstanceLock 成功之后调用本函数。**
void ensureAppMutex() {
  if (!Platform.isWindows) return;
  try {
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final createMutex = kernel32
        .lookupFunction<_CreateMutexWNative, _CreateMutexWDart>('CreateMutexW');
    final name = win32.TEXT(kAppMutexName);
    createMutex(Pointer<Void>.fromAddress(0), 0, name);
    win32.free(name);
  } catch (_) {
    // AppMutex 只是安装器额外保险，创建失败不影响应用正常运行。
  }
}

typedef _FindWindowExWNative =
    IntPtr Function(
      IntPtr hWndParent,
      IntPtr hWndChildAfter,
      Pointer<Void> lpszClass,
      win32.LPWSTR lpszWindow,
    );
typedef _FindWindowExWDart =
    int Function(
      int hWndParent,
      int hWndChildAfter,
      Pointer<Void> lpszClass,
      win32.LPWSTR lpszWindow,
    );
typedef _IsWindowVisibleNative = Int32 Function(IntPtr hWnd);
typedef _IsWindowVisibleDart = int Function(int hWnd);
typedef _ShowWindowNative = Int32 Function(IntPtr hWnd, Int32 nCmdShow);
typedef _ShowWindowDart = int Function(int hWnd, int nCmdShow);
typedef _SetForegroundWindowNative = Int32 Function(IntPtr hWnd);
typedef _SetForegroundWindowDart = int Function(int hWnd);

/// 尽力把已在运行的实例窗口置前（审阅意见 P1）。
///
/// 不能用 FindWindowW 按标题一次命中：C++ runner 创建窗口时就带了
/// 「MC 汉化启动器」标题，第二实例自己那个尚未 show 的窗口会抢先匹配。
/// 这里用 FindWindowExW 逐个枚举同标题顶层窗口，取第一个 visible 的，
/// 先 SW_RESTORE 恢复（最小化时 SetForegroundWindow 无效）再置前。
/// 全部失败也无所谓，调用方随后仍会弹置顶提示框。
void bringRunningWindowToFront() {
  if (!Platform.isWindows) return;
  try {
    final user32 = DynamicLibrary.open('user32.dll');
    final findWindowEx = user32
        .lookupFunction<_FindWindowExWNative, _FindWindowExWDart>(
          'FindWindowExW',
        );
    final isVisible = user32
        .lookupFunction<_IsWindowVisibleNative, _IsWindowVisibleDart>(
          'IsWindowVisible',
        );
    final showWindow = user32
        .lookupFunction<_ShowWindowNative, _ShowWindowDart>('ShowWindow');
    final setForeground = user32
        .lookupFunction<_SetForegroundWindowNative, _SetForegroundWindowDart>(
          'SetForegroundWindow',
        );
    final title = win32.TEXT(kAppWindowTitle);
    final nullClass = Pointer<Void>.fromAddress(0);
    var after = 0;
    for (var i = 0; i < 32; i++) {
      final hwnd = findWindowEx(0, after, nullClass, title);
      if (hwnd == 0) break;
      if (isVisible(hwnd) != 0) {
        showWindow(hwnd, 9); // SW_RESTORE
        setForeground(hwnd);
        break;
      }
      after = hwnd;
    }
    win32.free(title);
  } catch (_) {
    // 置前只是体验优化，失败仍会弹提示框，不阻止退出。
  }
}

typedef _MessageBoxWNative =
    Int32 Function(
      IntPtr hWnd,
      win32.LPWSTR lpText,
      win32.LPWSTR lpCaption,
      Uint32 uType,
    );
typedef _MessageBoxWDart =
    int Function(
      int hWnd,
      win32.LPWSTR lpText,
      win32.LPWSTR lpCaption,
      int uType,
    );

/// 第二个实例启动时给一句提示，避免用户以为「双击没反应」。
/// MB_TOPMOST | MB_SETFOREGROUND 保证锁屏/后台时也能看见，并明示
/// 单实例判据（锁文件路径）便于排障。
void showAlreadyRunningDialog() {
  try {
    final user32 = DynamicLibrary.open('user32.dll');
    final msgBox = user32.lookupFunction<_MessageBoxWNative, _MessageBoxWDart>(
      'MessageBoxW',
    );
    final text = win32.TEXT(
      'MC 汉化启动器已在运行，请切换到已打开的窗口。\n'
      '若反复出现此提示，请检查单实例锁文件：\n'
      '%TEMP%\\$kInstanceLockFileName',
    );
    final caption = win32.TEXT('MC 汉化启动器');
    // MB_ICONINFORMATION | MB_SETFOREGROUND | MB_TOPMOST
    msgBox(0, text, caption, 0x00050040);
    win32.free(text);
    win32.free(caption);
  } catch (_) {}
}
