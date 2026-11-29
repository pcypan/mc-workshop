/// 崩溃特征库扩充后的回归测试：覆盖新增特征与优先级排序。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/crash_analyzer.dart';
import 'package:mc_localizer_flutter/launcher/crash_patterns.dart';

void main() {
  group('特征库规模与唯一性', () {
    test('规则数量 30+ 且 id 唯一', () {
      expect(crashPatterns.length, greaterThanOrEqualTo(30));
      final ids = crashPatterns.map((p) => p.id).toList();
      expect(ids.toSet().length, ids.length, reason: 'id 必须唯一用于去重');
    });
  });

  group('新增特征命中', () {
    CrashDiagnosis diag(String log) => analyzeCrash(logTail: log, exitCode: 1);

    test('存档损坏', () {
      final d = diag('Corrupted level.dat: io.IOException');
      expect(d.causes.map((c) => c.title), contains('存档数据损坏'));
      expect(d.actions.map((a) => a.kind), contains(CrashActionKind.repairFiles));
    });

    test('缺 Fabric API', () {
      final d = diag('java.lang.NoClassDefFoundError: net/fabricmc/api/ModInitial');
      expect(d.causes.map((c) => c.title), contains('缺少 Fabric API'));
    });

    test('OptiFine 与 Sodium 冲突', () {
      final d = diag('Incompatibility detected: OptiFine and Sodium cannot coexist');
      expect(d.causes.map((c) => c.title), contains('OptiFine 与 Sodium/Rubidium 冲突'));
    });

    test('光影编译失败', () {
      final d = diag('shader compilation failed in shaders/final.fsh');
      expect(d.causes.map((c) => c.title), contains('光影着色器编译失败'));
    });

    test('端口占用', () {
      final d = diag('java.net.BindException: Address already in use');
      expect(d.causes.map((c) => c.title), contains('端口被占用'));
    });

    test('GC overhead 也触发调高内存动作', () {
      final d = diag('java.lang.OutOfMemoryError: GC overhead limit exceeded');
      expect(d.actions.map((a) => a.kind), contains(CrashActionKind.raiseMemory));
    });

    test('未命中已知特征时不瞎报', () {
      final d = diag('something weird happened');
      expect(d.causes, isEmpty);
    });

    test('多条命中按优先级降序', () {
      final d = diag(
        'java.lang.OutOfMemoryError: heap space\n'
        'shader compilation failed\n'
        'java.lang.NullPointerException',
      );
      expect(d.causes.length, 3);
      // OOM priority 100 > shader 70 > null 30
      expect(d.causes[0].title, contains('内存不足'));
      expect(d.causes[1].title, contains('光影'));
      expect(d.causes[2].title, contains('空指针'));
    });
  });
}
