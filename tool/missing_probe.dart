// 诊断：dump 指定 .minecraft 下每个实例的「体检缺失清单 + 补全 URL」。
// 用法: dart run tool/missing_probe.dart <.minecraft目录>
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/version_meta.dart';

void main(List<String> args) {
  final mcDir = args.isNotEmpty ? args[0] : r'D:\PCL2\.minecraft';
  final instances = scanInstances(mcDir);
  stdout.writeln('MC=$mcDir 实例数=${instances.length}');
  for (final inst in instances) {
    stdout.writeln('\n===== ${inst.id} (jar=${inst.hasClientJar} assets=${inst.hasAssetIndex}) =====');
    final meta = VersionMeta.load('$mcDir${Platform.pathSeparator}versions', inst.id);
    stdout.writeln('meta: id=${meta.id} inherits=${meta.inheritsFrom} jar=${meta.jar} '
        'assets=${meta.assets} assetIndexId=${meta.assetIndexId} '
        'mainClass=${meta.mainClass} libs=${meta.libraries.length}');
    final plan = buildLaunchPlan(LaunchSettings(
      minecraftDir: mcDir,
      versionId: inst.id,
      username: 'Steve',
      javaPath: 'java.exe',
    ));
    stdout.writeln('PLAN missing=${plan.missingFiles.length} warnings=${plan.warnings}');
    for (final m in plan.missingFiles.take(20)) {
      stdout.writeln('  PLAN-MISS $m');
    }
    final missing = collectMissingLaunchFiles(mcDir, inst.id);
    stdout.writeln('COLLECT missing=${missing.length}');
    for (final f in missing.take(30)) {
      stdout.writeln('  ${f.kind} | url=${f.url ?? "NULL"} | ${f.path}');
    }
  }
}
