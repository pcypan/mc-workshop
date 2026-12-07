/// 启动前的「安装完整性」自检。
///
/// 现场证据（2026-12-04 ~ 12-07，共 20 次 Windows Application Error）：
/// 崩溃全部落在 `mc_localizer_flutter.dll` 之外的 `flutter_windows.dll`，
/// 异常码固定 `0xc0000005` / `0xc000041d`，偏移只有 `0x3c1ca`、`0xfa13` 两个，
/// 且每条崩溃的进程几乎都紧贴「安装器刚收尾」的时刻启动（12-07 那次进程
/// 21:45:29 启动、安装器 21:45:10 收尾）。这类现场的共同点是**覆盖安装时
/// 有文件被占用没替换成功**，磁盘上留下「新 exe + 旧 data」或反过来的半套文件。
///
/// Dart 层拿不到这种崩溃的栈（它不是 Dart 异常），所以只能在启动早期拦住：
/// 引擎数据缺失/过小、或 `data/build_info.json` 里记的版本与当前 exe 不一致，
/// 就明确告诉用户重装，而不是让它在窗口消息里闪退。
library;

import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:win32/win32.dart' as win32;

/// `data/app.so` 的合理下限：正常 release 构建约 18~20 MB，
/// 低于 1 MB 只可能是空文件或写了一半。
const int kMinAppSoBytes = 1024 * 1024;

/// `data/icudtl.dat` 的合理下限（正常约 850 KB）。
const int kMinIcuBytes = 100 * 1024;

/// 构建标记文件名，落在 `data/` 下，由打包脚本写入。
const String kBuildInfoFile = 'build_info.json';

/// 自检不通过时返回给用户看的说明；通过返回 null。
///
/// [appVersion] 传当前 exe 的版本（`kAppVersionShort`），用于和构建标记比对。
/// [exeDir] 仅供测试注入，生产走 `Platform.resolvedExecutable`。
String? checkInstallIntegrity({
  required String appVersion,
  String? exeDir,
}) {
  final dir = exeDir ?? File(Platform.resolvedExecutable).parent.path;
  final sep = Platform.pathSeparator;
  final dataDir = Directory('$dir${sep}data');
  if (!dataDir.existsSync()) {
    return '找不到 data 目录（$dataDir）。\n'
        '程序文件不完整，请重新运行安装包，或换一个空目录全新安装。';
  }

  final appSo = File('$dir${sep}data${sep}app.so');
  if (!appSo.existsSync()) {
    return '找不到核心文件 data\\app.so。\n'
        '多半是覆盖安装时旧进程没退出，文件被跳过没替换成功。\n'
        '请先完全退出本程序，再重新运行安装包。';
  }
  final appSoSize = appSo.lengthSync();
  if (appSoSize < kMinAppSoBytes) {
    return '核心文件 data\\app.so 只有 $appSoSize 字节，明显不完整。\n'
        '请先完全退出本程序，再重新运行安装包覆盖安装。';
  }

  final icu = File('$dir${sep}data${sep}icudtl.dat');
  if (icu.existsSync() && icu.lengthSync() < kMinIcuBytes) {
    return '引擎数据 data\\icudtl.dat 只有 ${icu.lengthSync()} 字节，明显不完整。\n'
        '请先完全退出本程序，再重新运行安装包覆盖安装。';
  }

  // 构建标记：打包时写入「这批文件属于哪个版本」。旧版本没有这个文件，
  // 缺失就跳过比对（升级到本版后才开始生效），有就不允许跨版本混用。
  final marker = File('$dir${sep}data$sep$kBuildInfoFile');
  if (marker.existsSync()) {
    try {
      final raw = jsonDecode(marker.readAsStringSync());
      final recorded = raw is Map ? '${raw['app'] ?? ''}'.trim() : '';
      if (recorded.isNotEmpty && recorded != appVersion) {
        return '程序文件版本不一致：exe 是 $appVersion，data 目录是 $recorded。\n'
            '这是覆盖安装只替换了一半文件的典型状态（继续运行会在引擎层闪退）。\n'
            '请完全退出本程序后重新安装，或换新目录用便携版。';
      }
    } catch (_) {
      // 标记文件损坏按「没有」处理，不因此拦住启动。
    }
  }
  return null;
}

typedef _MessageBoxWNative = Int32 Function(
  IntPtr hWnd,
  win32.LPWSTR lpText,
  win32.LPWSTR lpCaption,
  Uint32 uType,
);
typedef _MessageBoxWDart = int Function(
  int hWnd,
  win32.LPWSTR lpText,
  win32.LPWSTR lpCaption,
  int uType,
);

/// 用系统 MessageBox 说明「文件不完整」，然后由调用方退出。
///
/// 此时 Flutter 引擎还没起来，不能用 showDialog；也用不了 Dart 的 print
/// 窗口（没有控制台）。失败时静默，不阻断退出。
void showInstallBrokenDialog(String reason) {
  try {
    final user32 = DynamicLibrary.open('user32.dll');
    final msgBox = user32.lookupFunction<_MessageBoxWNative, _MessageBoxWDart>(
      'MessageBoxW',
    );
    final text = win32.TEXT(
      '$reason\n\n'
      '如果反复出现：\n'
      '1) 打开任务管理器，确认没有 mc_localizer_flutter.exe 在运行；\n'
      '2) 再运行安装包（不要选「忽略/继续」，让它关掉占用进程）；\n'
      '3) 仍不行就解压便携版到新目录，避开覆盖安装。',
    );
    final caption = win32.TEXT('MC 汉化启动器 · 文件不完整');
    // MB_ICONERROR | MB_SETFOREGROUND | MB_TOPMOST
    msgBox(0, text, caption, 0x00050010);
    win32.free(text);
    win32.free(caption);
  } catch (_) {}
}

/// 写构建标记（打包脚本 / 测试用）。
void writeBuildInfo(String dataDir, String appVersion, {String? buildTime}) {
  final dir = Directory(dataDir);
  if (!dir.existsSync()) dir.createSync(recursive: true);
  final payload = <String, Object?>{
    'app': appVersion,
    'builtAt': buildTime ?? DateTime.now().toIso8601String(),
    'channel': 'release',
  };
  File('$dataDir${Platform.pathSeparator}$kBuildInfoFile')
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(payload));
}
