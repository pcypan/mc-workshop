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

  group('用户真实日志回归', () {
    CrashDiagnosis diag(String log) => analyzeCrash(logTail: log, exitCode: 1);

    // 对应 v1.7.4 用户截图：启动器回显 + 上次启动的 mod 前置缺失 + 本次 JPMS 冲突。
    const launcherEcho =
        '[启动器] Java: C:\\Program Files\\Java\\jdk-17\\bin\\java.exe\n'
        '[启动器] 主类: cpw.mods.bootstraplauncher.BootstrapLauncher\n'
        '[启动器] 游戏目录: D:\\MC\\MC汉化启动器\\.minecraft\\installed\\受害者';
    const jpmsLine =
        'Exception in thread "main" java.lang.module.ResolutionException: '
        'Module minecraft contains package net.minecraft.client, '
        'module xxx_1.20_1 exports package net.minecraft.client to minecraft';
    const missingDepLine =
        "19:49:28,481 [main] ERROR net.minecraftforge.fml.loading.ModSorter - "
        "Missing or unsupported mandatory dependencies: Mod ID: 'citadel', "
        'Requested by: alexscaves';

    test('启动器主类回显不再误报加载器引导失败', () {
      final d = diag('$launcherEcho\n$jpmsLine');
      expect(d.causes.map((c) => c.title), isNot(contains('加载器引导失败')));
      expect(d.causes.map((c) => c.title), contains('模组模块（JPMS）冲突'));
    });

    test('JPMS 冲突优先于前置缺失且前置仍能提取', () {
      final d = diag('$launcherEcho\n$missingDepLine\n$jpmsLine');
      expect(d.causes.length, 2);
      expect(d.causes[0].title, contains('JPMS'));
      expect(d.causes[1].title, contains('缺少前置模组'));
      expect(d.missingModIds, contains('citadel'));
    });

    test('JPMS 只给定位可疑 Mod，不给切换 Java / 补全文件', () {
      final d = diag(jpmsLine);
      final kinds = d.actions.map((a) => a.kind).toList();
      expect(kinds, contains(CrashActionKind.locateMod));
      expect(kinds, isNot(contains(CrashActionKind.switchJava)));
      expect(kinds, isNot(contains(CrashActionKind.repairFiles)));
    });

    test('真正的引导失败仍能命中且不再建议补全依赖', () {
      final d = diag(
        'Error: Could not find or load main class '
        'cpw.mods.bootstraplauncher.BootstrapLauncher',
      );
      expect(d.causes.map((c) => c.title), contains('加载器引导失败'));
      final bootstrap = d.causes.firstWhere((c) => c.title == '加载器引导失败');
      expect(bootstrap.suggestion, isNot(contains('补全依赖')));
    });

    test('堆栈里仅出现 BootstrapLauncher 主类不算引导失败', () {
      final d = diag(
        'java.lang.RuntimeException: something else\n'
        '  at cpw.mods.bootstraplauncher.BootstrapLauncher.main(BootstrapLauncher.java:141)',
      );
      expect(d.causes.map((c) => c.title), isNot(contains('加载器引导失败')));
    });
  });
}
