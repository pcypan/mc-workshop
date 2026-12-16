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

/// 自检不通过时返回给用户看的说明；通过（或只是轻微不一致）返回 null。
///
/// [appVersion] 传当前 exe 的版本（`kAppVersionShort`），用于和构建标记比对。
/// [exeDir] 仅供测试注入，生产走 `Platform.resolvedExecutable`。
/// [warn] 可选回调：发现「不一致但不足以判定损坏」时调用，调用方可以选择
/// 提示用户但不阻断启动。不传就完全静默。
String? checkInstallIntegrity({
  required String appVersion,
  String? exeDir,
  void Function(String detail)? warn,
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
  // 缺失就跳过比对（升级到本版后才开始生效）。
  //
  // ── 为什么不再「字符串不等就拦住」────────────────────────────────
  // 曾经的做法是 recorded != appVersion 就判定半套文件并阻断启动。实测这个
  // 判据太粗，误伤了大量无害情形，而真正的损坏它又查不出来：
  //
  //   * 无害但会被拦：改版本号后直接 flutter build（没跑打包脚本）→ 标记陈旧；
  //     便携版被手动覆盖 exe；开发机反复编译；安装器与编译产物版本错位。
  //     这些情况文件完全一致，拦住启动纯属误伤，用户只能看到「版本不一致」
  //     却不知道「到底哪儿坏了」。
  //   * 真损坏却查不出：覆盖安装只替换了一半文件时，app.so 与 flutter_assets
  //     的版本可能「恰好都叫 1.7.43」，但里面的资源是旧的——字符串比对放行。
  //
  // 所以改成**分层判定**：
  //   1) 上面的体积检查是硬门槛（空文件 / 写一半），不合格直接拦——这才是
  //      真正会让引擎 0xc0000005 闪退的状态；
  //   2) 版本标记只用来区分「跨大版本混用」与「同一大版本内的陈旧标记」。
  //      跨大版本（如 exe 1.8.x + data 1.7.x）仍拦，因为引擎/资源不兼容；
  //      同一大版本内的差异只发警告，不阻断启动。
  final marker = File('$dir${sep}data$sep$kBuildInfoFile');
  if (!marker.existsSync()) return null;

  String recorded = '';
  try {
    // 打包/部署脚本可能用 PowerShell 的 `Set-Content -Encoding UTF8` 写出带 BOM
    // 的文件（实测 D 盘那份就是 `\uFEFF{`）。jsonDecode 遇 BOM 直接
    // FormatException，会被下面当成「标记损坏 → 按没有处理」静默跳过比对，
    // 于是真正该拦的跨大版本混用反而放行了。这里先剥掉 BOM。
    var text = marker.readAsStringSync();
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    final raw = jsonDecode(text.trim());
    recorded = raw is Map ? '${raw['app'] ?? ''}'.trim() : '';
  } catch (_) {
    // 标记文件损坏按「没有」处理，不因此拦住启动。
    return null;
  }
  if (recorded.isEmpty || recorded == appVersion) return null;

  // 跨大版本：前两段不同（1.7.x vs 1.8.x）。这种混用容易真的崩，仍然拦。
  final exeMajor = _majorMinor(appVersion);
  final dirMajor = _majorMinor(recorded);
  if (exeMajor.isNotEmpty && dirMajor.isNotEmpty && exeMajor != dirMajor) {
    return '程序文件版本跨大版本不一致：exe 是 $appVersion，data 目录是 $recorded。\n'
        '这是覆盖安装只替换了一半文件的典型状态（继续运行会在引擎层闪退）。\n'
        '请完全退出本程序后重新安装，或换新目录用便携版。';
  }

  /// 同一大版本内的差异：文件体积检查已经通过，极可能是标记陈旧（改了版本号
  /// 但没走完整打包流程、手动换了 exe 等）。提示但不阻断。
  warn?.call('exe 是 $appVersion，data 目录标记是 $recorded。'
      '文件体积检查已通过，按标记陈旧处理，继续启动。'
      '若后续出现闪退，请重新运行安装包。');
  return null;
}

/// 检查 `app.so` 与 `flutter_assets` 是否属于同一次构建。
///
/// 这是版本字符串比对查不出来的真实损坏：覆盖安装只替换了一半文件时，
/// `data/app.so` 与 `data/flutter_assets/` 可能来自两个不同版本的构建，
/// 但两边的「版本字符串」都还是同一个（app.so 里根本没有版本号）。
///
/// 判定依据是**修改时间**：正常一次构建里两者相差只有几秒到几十秒；
/// 若相差超过阈值，说明有一半是旧的。返回 null 表示正常，否则返回说明。
String? checkBuildCoherence({String? exeDir, Duration tolerance = const Duration(minutes: 5)}) {
  final dir = exeDir ?? File(Platform.resolvedExecutable).parent.path;
  final sep = Platform.pathSeparator;
  final appSo = File('$dir${sep}data${sep}app.so');
  final assets = Directory('$dir${sep}data${sep}flutter_assets');
  if (!appSo.existsSync() || !assets.existsSync()) return null;

  DateTime? newest;
  try {
    for (final e in assets.listSync(recursive: true)) {
      if (e is! File) continue;
      final t = e.lastModifiedSync();
      if (newest == null || t.isAfter(newest)) newest = t;
    }
  } catch (_) {
    return null;
  }
  if (newest == null) return null;

  final soTime = appSo.lastModifiedSync();
  final gap = soTime.difference(newest).abs();
  if (gap <= tolerance) return null;

  final older = soTime.isBefore(newest) ? 'app.so' : 'flutter_assets';
  return '核心文件来自两次不同的构建：$older 明显更旧'
      '（app.so ${_fmt(soTime)}，flutter_assets ${_fmt(newest)}，'
      '相差 ${gap.inMinutes} 分钟）。\n'
      '这是覆盖安装只替换了一半文件的典型状态，继续运行会在引擎层闪退。\n'
      '请完全退出本程序后重新安装，或换新目录用便携版。';
}

String _fmt(DateTime t) =>
    '${t.year}-${_two(t.month)}-${_two(t.day)} ${_two(t.hour)}:${_two(t.minute)}';

String _two(int v) => v < 10 ? '0$v' : '$v';

/// 启动自检收集到的「不一致但不足以判定损坏」条目，供诊断包引用。
///
/// 放在这个 library 里而不是 main.dart，是为了让诊断包不必反过来 import
/// main（会拖进整个 UI 依赖链）。
final List<String> kInstallWarnings = <String>[];

/// 取版本号的前两段（`1.7.44+1` → `1.7`），用于区分大版本。
String _majorMinor(String version) {
  final core = version.split('+').first.trim();
  final parts = core.split('.');
  if (parts.length < 2) return core;
  return '${parts[0]}.${parts[1]}';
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
