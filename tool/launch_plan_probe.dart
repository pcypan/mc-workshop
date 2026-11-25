// 启动链路探针：不启动游戏，只验证「扫描实例 → 选 Java → 生成启动计划」。
//
// 用法：
//   dart run tool/launch_plan_probe.dart [.minecraft 目录] [实例 id]
// 不传参数时用 D:\PCL2\.minecraft 和第一个 NeoForge 实例。
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

Future<void> main(List<String> args) async {
  final mcDir = args.isNotEmpty ? args[0] : r'D:\PCL2\.minecraft';
  stdout.writeln('== 目录 ==');
  stdout.writeln('minecraft: $mcDir  存在=${Directory(mcDir).existsSync()}');

  stdout.writeln('\n== 实例 ==');
  final instances = scanInstances(mcDir);
  if (instances.isEmpty) {
    stderr.writeln('没有扫描到实例');
    exit(2);
  }
  for (final i in instances) {
    stdout.writeln(
      '- ${i.id} | ${i.loader} ${i.loaderVersion} | MC ${i.mcVersion} | '
      'Java ${i.javaMajor} | jar=${i.hasClientJar} assets=${i.hasAssetIndex} | '
      'mods ${i.modsEnabled}/${i.modsDisabled} | 隔离=${i.isolatedMods} | '
      '${(i.sizeBytes / 1024 / 1024).toStringAsFixed(1)} MB',
    );
  }

  final target = args.length > 1
      ? instances.firstWhere((e) => e.id == args[1])
      : instances.first;

  stdout.writeln('\n== Java 探测 ==');
  final javas = await findJavaRuntimes(
    minecraftDir: mcDir,
    extraRoots: [
      '${Platform.environment['APPDATA']}/com.example/mc_localizer_flutter/java',
    ],
  );
  for (final j in javas) {
    stdout.writeln('- ${j.label}  ${j.source}  ${j.path}');
  }
  stdout.writeln('共 ${javas.length} 个');

  stdout.writeln('\n== 启动计划（${target.id}）==');
  final need = target.javaMajor > 0 ? target.javaMajor : 21;
  final picked = pickJava(javas, need);
  stdout.writeln('需要 Java $need → ${picked?.path ?? '未找到'}');

  final plan = buildLaunchPlan(
    LaunchSettings(
      minecraftDir: mcDir,
      versionId: target.id,
      username: 'Steve',
      javaPath: picked?.path ?? '',
      maxMemoryMb: 4096,
    ),
  );
  stdout.writeln('主类: ${plan.mainClass}');
  stdout.writeln('JVM 参数: ${plan.jvmArgs.length} 项');
  stdout.writeln('游戏参数: ${plan.gameArgs.length} 项');
  stdout.writeln('classpath 分号数: ${plan.jvmArgs.join(' ').split(';').length}');
  stdout.writeln('缺失文件: ${plan.missingFiles.length}');
  for (final m in plan.missingFiles.take(10)) {
    stdout.writeln('  MISS $m');
  }
  stdout.writeln('警告: ${plan.warnings.length}');
  for (final w in plan.warnings) {
    stdout.writeln('  ! $w');
  }
  stdout.writeln('命令行总长: ${plan.commandLine.join(' ').length} 字符');
  stdout.writeln(
    '关键游戏参数: ${plan.gameArgs.where((a) => a.length < 40).take(24).join(' ')}',
  );
  stdout.writeln('ready=${plan.ready}');
  exit(plan.missingFiles.isEmpty && plan.mainClass.isNotEmpty ? 0 : 3);
}
