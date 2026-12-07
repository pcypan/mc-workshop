// 只读探针：给若干「游戏根」，打印每个根能被识别出的实例、可启动性与缺失文件。
// 不启动游戏、不改任何配置。
//
// 用法：dart run tool/instances_probe.dart <根1> [根2 ...]
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';

Future<void> main(List<String> roots) async {
  for (final root in roots) {
    print('\n=== $root');
    if (!Directory(root).existsSync()) {
      print('  目录不存在');
      continue;
    }
    final insts = scanInstances(root);
    if (insts.isEmpty) {
      print('  识别到 0 个实例');
      continue;
    }
    final all = await findJavaRuntimes(
      minecraftDir: root,
      extraRoots: ['D:\\MC 模组工坊\\userdata\\java'],
    );
    for (final i in insts) {
      final need = i.javaMajor > 0 ? i.javaMajor : 21;
      final java = pickJava(all, need);
      var planInfo = 'plan=n/a';
      if (java != null) {
        final plan = buildLaunchPlan(
          LaunchSettings(
            minecraftDir: root,
            versionId: i.id,
            username: 'Steve',
            javaPath: java.path,
            maxMemoryMb: 4096,
          ),
        );
        planInfo = 'plan.ready=${plan.ready} 缺文件=${plan.missingFiles.length}'
            '${plan.missingFiles.isEmpty ? '' : '（例: ${plan.missingFiles.take(3).join(' | ')}）'}';
      } else {
        planInfo = 'plan=无满足 Java $need 的运行时';
      }
      print('  - ${i.id}');
      print('      mc=${i.mcVersion} loader=${i.loader} ${i.loaderVersion}'
          ' java=$need mods=${i.modsEnabled} 隔离=${i.isolatedMods}');
      print('      库=${i.totalLibraries - i.missingLibraries}/${i.totalLibraries}'
          ' 客户端jar=${i.hasClientJar} 资源索引=${i.hasAssetIndex}'
          ' 可启动=${i.launchable}');
      print('      $planInfo');
    }
  }
}
