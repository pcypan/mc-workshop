/// 崩溃日志模块测试：验证初始化幂等、日志落点与写入，以及崩溃日志目录
/// 与 AppConfig.resolveDataDir 的便携 / APPDATA 判定保持一致。
library;

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mc_localizer_flutter/core/diagnostics/crash_logger.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('crash_logger_test_'));
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('注入 dataDir 后日志落在该目录的 logs/ 下', () {
    initCrashLogger(dataDir: tmp.path);
    initCrashLogger(dataDir: tmp.path); // 重复调用不应抛异常
    final p = currentCrashLogPath;
    expect(p, endsWith('.txt'));
    expect(p, contains('logs'));
    expect(File(p).parent.path,
        '${tmp.path}${Platform.pathSeparator}logs');
    expect(File(p).parent.existsSync(), isTrue);
  });

  test('FlutterError 被写入当前日志文件', () {
    initCrashLogger(dataDir: tmp.path);
    final p = currentCrashLogPath;
    final before = File(p).existsSync() ? File(p).readAsStringSync() : '';
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: 'TEST_CRASH_MARKER',
        library: 'crash_logger_test',
      ),
    );
    // 写入是同步的，立刻可读
    final after = File(p).readAsStringSync();
    expect(after.length, greaterThanOrEqualTo(before.length));
    expect(after, contains('flutter'));
    expect(after, contains('TEST_CRASH_MARKER'));
  });

  group('resolveCrashDataDir（与配置数据目录同判定）', () {
    test('显式 dataDir 优先，原样返回', () {
      expect(
        resolveCrashDataDir(dataDir: tmp.path),
        tmp.path,
      );
    });

    test('便携模式：exe 同级 userdata 有 config.json → 崩溃日志同目录', () {
      final exeDir = Directory('${tmp.path}${Platform.pathSeparator}app')
        ..createSync(recursive: true);
      final portable = Directory(
        '${exeDir.path}${Platform.pathSeparator}userdata',
      )..createSync(recursive: true);
      File('${portable.path}${Platform.pathSeparator}config.json')
          .writeAsStringSync('{}');
      expect(
        resolveCrashDataDir(
          env: {'APPDATA': tmp.path},
          exeDir: exeDir.path,
        ),
        portable.path,
      );
    });

    test('非便携 → 与 AppConfig 走同一 APPDATA 历史目录', () {
      final exeDir = Directory('${tmp.path}${Platform.pathSeparator}app2')
        ..createSync(recursive: true);
      final legacy = Directory(
        '${tmp.path}${Platform.pathSeparator}com.example'
        '${Platform.pathSeparator}mc_localizer_flutter',
      )..createSync(recursive: true);
      File('${legacy.path}${Platform.pathSeparator}config.json')
          .writeAsStringSync('{}');
      expect(
        resolveCrashDataDir(
          env: {'APPDATA': tmp.path},
          exeDir: exeDir.path,
        ),
        legacy.path,
      );
    });

    test('无 dataDir 且无法判定目录 → 返回 null（静默降级）', () {
      expect(resolveCrashDataDir(env: {}, exeDir: ''), isNull);
      expect(resolveCrashDataDir(dataDir: ''), isNull);
    });
  });
}
