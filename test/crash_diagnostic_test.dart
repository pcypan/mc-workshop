import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/crash_analyzer.dart';

void main() {
  group('buildDiagnosticReport 诊断信息文本', () {
    final diagnosed = analyzeCrash(
      logTail: '''
---- Minecraft Crash Report ----
Description: Ticking entity
java.lang.OutOfMemoryError: Java heap space
    at net.minecraft.world.World.tick(World.java:123)
''',
      exitCode: 1,
    );

    test('包含全部运行环境字段', () {
      final text = buildDiagnosticReport(
        diagnosed,
        appVersion: '1.2',
        timestamp: '2026-11-19 18:00:00',
        mcVersion: '1.21.1',
        loader: 'NeoForge',
        javaVersion: '21.0.5',
        javaMajor: 21,
        maxMemoryMb: 4096,
      );
      expect(text, contains('MC 模组工坊 · 崩溃诊断信息'));
      expect(text, contains('时间: 2026-11-19 18:00:00'));
      expect(text, contains('启动器版本: v1.2'));
      expect(text, contains('游戏版本: 1.21.1'));
      expect(text, contains('加载器: NeoForge'));
      expect(text, contains('Java: 21.0.5（major 21）'));
      expect(text, contains('最大内存: 4096 MB'));
    });

    test('包含归因结果、原因与建议', () {
      final text = buildDiagnosticReport(diagnosed, appVersion: '1.2');
      expect(text, contains('[诊断结果]'));
      expect(text, contains('OutOfMemoryError'));
      expect(text, contains('[可能原因'));
      expect(text, contains('建议:'));
    });

    test('关键日志行与摘录都带上', () {
      final text = buildDiagnosticReport(diagnosed, appVersion: '1.2');
      expect(text, contains('[关键日志行]'));
      expect(text, contains('[崩溃报告摘录]'));
      expect(text, contains('Ticking entity'));
    });

    test('附带最近日志行', () {
      final text = buildDiagnosticReport(
        diagnosed,
        appVersion: '1.2',
        recentLog: const ['[启动器] 启动中…', 'Loading mod foo'],
      );
      expect(text, contains('[最近日志（末尾 2 行）]'));
      expect(text, contains('Loading mod foo'));
    });

    test('缺省字段用占位文案，不抛异常', () {
      final text = buildDiagnosticReport(CrashDiagnosis.clean, appVersion: '');
      expect(text, contains('启动器版本: 未知'));
      expect(text, contains('游戏版本: 未选择'));
      expect(text, contains('Java: 未探测'));
      expect(text, contains('最大内存: 未设置'));
      expect(text, contains('没有检测到崩溃'));
    });

    test('用户主动停止的诊断也能生成文本', () {
      final stopped = analyzeCrash(logTail: 'bye', exitCode: 1, userStopped: true);
      final text = buildDiagnosticReport(stopped, appVersion: '1.2');
      expect(text, contains('游戏已由用户停止'));
    });
  });

  group('可操作修复建议', () {
    test('OOM 给出调高内存动作', () {
      final d = analyzeCrash(
        logTail: 'java.lang.OutOfMemoryError: Java heap space',
        exitCode: 1,
      );
      expect(d.actions.map((a) => a.kind), contains(CrashActionKind.raiseMemory));
    });

    test('Java 版本错误与重复 Mod 分别给出动作', () {
      final java = analyzeCrash(
        logTail: 'UnsupportedClassVersionError: class file version 65.0',
        exitCode: 1,
      );
      expect(java.actions.map((a) => a.kind), contains(CrashActionKind.switchJava));

      final dup = analyzeCrash(
        logTail: 'DuplicateModsFoundException: duplicate mod jar',
        exitCode: 1,
      );
      expect(dup.actions.map((a) => a.kind), contains(CrashActionKind.locateMod));
    });

    test('导入 zip 日志包能复用同一套分析规则', () async {
      final tmp = Directory.systemTemp.createTempSync('crash_zip_test');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final archive = Archive()
        ..addFile(
          ArchiveFile.string(
            'logs/latest.log',
            'java.lang.OutOfMemoryError: Java heap space',
          ),
        );
      final zip = File('${tmp.path}${Platform.pathSeparator}crash.zip')
        ..writeAsBytesSync(ZipEncoder().encode(archive)!);

      final d = await analyzeCrashArchive(zip.path);
      expect(d.crashed, isTrue);
      expect(d.actions.map((a) => a.kind), contains(CrashActionKind.raiseMemory));
    });
  });
}
