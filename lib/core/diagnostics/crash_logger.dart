/// 本地崩溃日志：把 Flutter 框架错误与 Dart 未捕获异常写入数据目录。
///
/// 设计原则：
/// - 依赖克制：只依赖 dart:io + 纯 Dart 的 AppConfig.resolveDataDir()，不引入
///   任何需要初始化顺序的插件。日志初始化发生在 AppConfig 实例加载之前，
///   因此复用的是纯静态判定逻辑，而不是 AppConfig 实例。
/// - 目录与 AppConfig.dataDir 完全一致（两边都走 resolveDataDir），确保设置页
///   的诊断包能从 `${cfg.dataDir}/logs` 读到刚产生的崩溃日志。此前崩溃日志走
///   独立的「exe 同级 userdata」探测，标准安装版会写进安装目录，诊断包却去
///   APPDATA 读，两边对不上（便携版路径恰好重合才正常）。
/// - 探测失败时静默降级为不记录，不影响启动。
/// - 每个会话一个文件，追加写入，单次最多保留 20 个文件，避免无限膨胀。
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../app_config.dart' show AppConfig;

/// 当前会话的崩溃日志文件（初始化成功后非空，供设置页展示/导出）。
String? _currentLogPath;

/// 全局异常处理器是否已安装。即使日志目录判不出来，也必须装处理器：
/// 否则精简版 Windows / 权限受限环境下应用对未捕获异常完全无兜底。
bool _handlersInstalled = false;

String get currentCrashLogPath => _currentLogPath ?? '';

/// 纯函数：算出崩溃日志应落在哪个数据目录。
///
/// 与 `AppConfig.resolveDataDir()` 共用同一套便携 / APPDATA 判定，保证日志目录
/// 与配置、词库、诊断包完全一致。参数仅用于测试注入；生产环境不传。
/// 返回 null 表示无法判定（非 Windows 且无注入、或无 APPDATA），调用方降级。
String? resolveCrashDataDir({
  String? dataDir,
  Map<String, String>? env,
  String? exeDir,
}) {
  final resolved = dataDir ?? AppConfig.resolveDataDir(env, exeDir);
  if (resolved.isEmpty) return null;
  return resolved;
}

Directory? _detectUserDataDir() {
  try {
    final resolved = resolveCrashDataDir();
    if (resolved == null) return null;
    final d = Directory(resolved);
    // 不在这里创建目录：initCrashLogger 会递归创建其下的 logs/，
    // 避免在标准安装版的安装目录里留下一个无用的空 userdata/。
    return d;
  } catch (_) {
    return null;
  }
}

/// 初始化全局错误捕获。应在 WidgetsFlutterBinding.ensureInitialized() 之后、
/// runApp() 之前调用；重复调用是幂等的。
///
/// [dataDir] 可注入以便测试隔离；生产环境省略，走 resolveDataDir 自动判定。
void initCrashLogger({String? dataDir}) {
  final base = dataDir != null
      ? (dataDir.isEmpty ? null : Directory(dataDir))
      : _detectUserDataDir();
  if (base == null) {
    // 目录判不出来时只放弃「落盘」，不放弃「兜底」。
    _currentLogPath = null;
  } else {
    final logDir = Directory('${base.path}${Platform.pathSeparator}logs');
    try {
      if (!logDir.existsSync()) logDir.createSync(recursive: true);
      final stamp = DateTime.now();
      final name = 'crash_${stamp.year}${_two(stamp.month)}${_two(stamp.day)}_'
          '${_two(stamp.hour)}${_two(stamp.minute)}${_two(stamp.second)}.txt';
      _currentLogPath = '${logDir.path}${Platform.pathSeparator}$name';
      _trimOldLogs(logDir);
    } catch (_) {
      _currentLogPath = null;
    }
  }

  // 幂等：重复初始化不重复链式包装；即使上面没能落盘，处理器也必须安装。
  if (_handlersInstalled) return;
  _handlersInstalled = true;
  // 已有错误处理器也要保留：链式调用，不吞掉原有逻辑。
  final prevFlutter = FlutterError.onError;
  FlutterError.onError = (FlutterErrorDetails details) {
    _write('flutter', details.exceptionAsString(), details.stack);
    prevFlutter?.call(details);
  };
  final prevPlatform = PlatformDispatcher.instance.onError;
  PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    _write('dart', error.toString(), stack);
    return prevPlatform?.call(error, stack) ?? false;
  };
}

String _two(int n) => n.toString().padLeft(2, '0');

void _trimOldLogs(Directory logDir) {
  try {
    final files = logDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.txt'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    for (final f in files.skip(20)) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  } catch (_) {}
}

/// 仅供测试：重置处理器安装标记，让每个用例能从干净状态验证幂等性。
void resetCrashLoggerForTest() {
  _handlersInstalled = false;
  _currentLogPath = null;
}

/// 追加一条业务诊断日志到当前会话的崩溃日志文件。
/// 用于把 onWarn 这类"被 UI 吞掉"的警告也落盘，方便远程复现后排查；
/// 内部全程静默降级，日志目录不可写时不影响主流程。
void logDiagnostic(String message) => _write('diagnostic', message, null);

void _write(String kind, String message, StackTrace? stack) {
  final path = _currentLogPath;
  if (path == null) return;
  try {
    final buf = StringBuffer()
      ..writeln('=== $kind @ ${DateTime.now().toIso8601String()} ===')
      ..writeln(message)
      ..writeln(stack ?? '(no stack)')
      ..writeln();
    File(path).writeAsStringSync(buf.toString(), mode: FileMode.append);
  } catch (_) {}
}
