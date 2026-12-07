// 实机全链路（汉化产物 → 安装 → 启动 → 重新打包成整合包）。
//
// 汉化段由 tool/localize_smoke.dart 先跑出 `*_汉化.zip`；本脚本接着吃这个产物：
//   ① installSelfContainedModpack 真装到干净安装根（走安装根防护）
//   ② registerInstalledModpackInLibrary 登记 + 扫描分组
//   ③ 选可启动实例，找 Java，buildLaunchPlan 建计划，GameRunner 真启动到主菜单
//   ④ exportGameInstancePack 把装好的实例重新打包成 mrpack，并核对产物结构
//
// 用法：
//   dart run tool/full_chain_e2e.dart <汉化.zip> <安装根> <数据目录> <输出.mrpack> [超时秒]
//
// stdout 结构化前缀：PHASE <段> <比例> <说明> / RESULT k=v / ERROR msg
// 退出码：0 全通；2 参数错；3 安装失败；4 启动失败；5 打包失败。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import 'package:mc_localizer_flutter/core/game_instance_pack.dart';
import 'package:mc_localizer_flutter/launcher/crash_analyzer.dart';
import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/modpack_registry.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

void _phase(String seg, double ratio, String detail) =>
    stdout.writeln('PHASE $seg ${ratio.toStringAsFixed(3)} $detail');

void _result(Map<String, Object?> kv) => stdout.writeln(
    'RESULT ${kv.entries.map((e) => '${e.key}=${e.value}').join(' ')}');

int _countFiles(String dir) {
  try {
    final d = Directory(dir);
    if (!d.existsSync()) return 0;
    return d.listSync(recursive: true).whereType<File>().length;
  } catch (_) {
    return 0;
  }
}

Future<void> main(List<String> args) async {
  if (args.length < 4) {
    stderr.writeln('用法：dart run tool/full_chain_e2e.dart '
        '<汉化.zip> <安装根> <数据目录> <输出.mrpack> [超时秒]');
    exit(2);
  }
  final pack = args[0];
  final installRoot = args[1];
  final dataDir = args[2];
  final outMrpack = args[3];
  final launchTimeout = args.length > 4 ? (int.tryParse(args[4]) ?? 240) : 240;
  if (!File(pack).existsSync()) {
    stdout.writeln('ERROR 汉化包不存在: $pack');
    exit(2);
  }
  final sep = Platform.pathSeparator;

  // ---------- ① 安装 ----------
  _phase('install', 0, '安装到 $installRoot');
  final sw = Stopwatch()..start();
  late SelfContainedResult instRes;
  try {
    instRes = await installSelfContainedModpack(
      pack,
      installRoot,
      searchRoots: ['$dataDir${sep}modpack_work'],
      dataDir: dataDir,
      onStage: (stage, done, total, msg) => _phase(
        'install',
        total > 0 ? done / total : 0.5,
        '$stage $done/$total $msg',
      ),
      onFailures: (n) => stdout.writeln('WARN 失败文件 $n'),
      onMissing: (list) => stdout.writeln('WARN 缺文件 ${list.length}'),
    );
  } on InstallRootException catch (e) {
    stdout.writeln('ERROR 安装根被拒: $e');
    exit(3);
  } catch (e) {
    stdout.writeln('ERROR 安装异常: $e');
    exit(3);
  }
  sw.stop();
  _phase('install', 1, '安装完成');
  final targetDir = instRes.targetDir;
  _result({
    'installedName': instRes.name,
    'targetDir': targetDir,
    'files': instRes.fileCount,
    'gameSource': instRes.source.name,
    'installMs': sw.elapsedMilliseconds,
    'targetFilesOnDisk': _countFiles(targetDir),
  });

  // ---------- ② 登记 + 扫描 ----------
  final added = registerInstalledModpackInLibrary(
    dataDir: dataDir,
    targetDir: targetDir,
    packName: instRes.name,
  );
  final instances = scanInstances(targetDir);
  _result({
    'libraryAdded': added,
    'instanceCount': instances.length,
    'launchable': instances.where((e) => e.launchable).length,
  });
  for (final i in instances) {
    _phase('scan', 1, '实例 ${i.id} · ${i.mcVersion} · ${i.loader}'
        '${i.loaderVersion.isEmpty ? '' : ' ${i.loaderVersion}'}'
        ' · mods=${i.modsEnabled} · 可启动=${i.launchable}');
  }
  final launchable = instances.where((e) => e.launchable).toList();
  if (launchable.isEmpty) {
    stdout.writeln('ERROR 没有可启动实例');
    exit(4);
  }
  final inst = launchable.first;

  // ---------- ③ 启动 ----------
  final need = inst.javaMajor > 0 ? inst.javaMajor : 21;
  final all = await findJavaRuntimes(
    minecraftDir: targetDir,
    extraRoots: ['D:\\MC 模组工坊\\userdata\\java'],
  );
  final java = pickJava(all, need);
  if (java == null) {
    stdout.writeln('ERROR 没有满足 Java $need 的运行时（找到 ${all.length} 个）');
    exit(4);
  }
  _result({'java': java.path, 'javaVersion': java.version, 'need': need});

  final plan = buildLaunchPlan(
    LaunchSettings(
      minecraftDir: targetDir,
      versionId: inst.id,
      username: 'Steve',
      javaPath: java.path,
      maxMemoryMb: 4096,
    ),
  );
  _result({
    'mainClass': plan.mainClass,
    'missingFiles': plan.missingFiles.length,
    'ready': plan.ready,
  });
  if (!plan.ready) {
    for (final m in plan.missingFiles.take(8)) {
      _phase('launch', 0, 'MISS $m');
    }
    stdout.writeln('ERROR 启动计划不完整');
    exit(4);
  }

  final runner = GameRunner();
  var reachedMenu = false;
  var sawBackend = false;
  var lines = 0;
  runner.output.listen((line) {
    lines++;
    if (line.contains('Backend library:')) sawBackend = true;
    if (line.contains('Sound engine started') ||
        line.contains('OpenAL initialized') ||
        line.contains('Narrator library')) {
      reachedMenu = true;
    }
    if (sawBackend || reachedMenu || line.contains('Exception') ||
        line.contains('Error')) {
      stdout.writeln('  | $line');
    }
  });
  _phase('launch', 0, '启动 ${inst.id}…');
  final resultFuture = runner.launch(plan);
  final deadline = DateTime.now().add(Duration(seconds: launchTimeout));
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    if (reachedMenu || !runner.running) break;
  }
  if (reachedMenu) {
    _phase('launch', 1, '已进主菜单，5 秒后结束游戏');
    await Future<void>.delayed(const Duration(seconds: 5));
    await runner.stop();
  } else if (runner.running) {
    _phase('launch', 1, '超时 ${launchTimeout}s 未进主菜单，结束游戏');
    await runner.stop();
  }
  final result = await resultFuture.timeout(
    const Duration(seconds: 90),
    onTimeout: () => const GameResult(
      exitCode: -99,
      duration: Duration.zero,
      crashed: true,
      crashReportPath: null,
      tail: '等待进程退出超时',
    ),
  );
  final diag = analyzeCrash(
    reportPath: result.crashReportPath,
    logTail: result.tail,
    exitCode: result.exitCode,
    userStopped: result.stoppedByUser,
  );
  _result({
    'reachedMenu': reachedMenu,
    'lwjgl': sawBackend,
    'exitCode': result.exitCode,
    'crashed': result.crashed,
    'runSeconds': result.duration.inSeconds,
    'logLines': lines,
    'diagnosis': diag.headline,
  });
  runner.dispose();
  if (!reachedMenu) {
    stdout.writeln('ERROR 未进主菜单');
    exit(4);
  }

  // ---------- ④ 重新打包成整合包 ----------
  _phase('pack', 0, '导出实例为 mrpack');
  final modsDir = resourceDirForPacking(targetDir, inst.id, 'mods');
  final configDir = resourceDirForPacking(targetDir, inst.id, 'config');
  final rpDir = resourceDirForPacking(targetDir, inst.id, 'resourcepacks');
  final spDir = resourceDirForPacking(targetDir, inst.id, 'shaderpacks');
  final savesDir = resourceDirForPacking(targetDir, inst.id, 'saves');
  final extraDirs = <String, String>{};
  for (final sub in kInstancePackAutoDirs) {
    final p = resourceDirForPacking(targetDir, inst.id, sub);
    if (p.isEmpty || !Directory(p).existsSync()) continue;
    extraDirs[sub] = p;
  }
  _result({
    'modsDir': modsDir,
    'modsFiles': _countFiles(modsDir),
    'extraDirs': extraDirs.keys.join(','),
  });
  final res = await exportGameInstancePack(
    modsDir: modsDir,
    outputPath: outMrpack,
    name: instRes.name,
    packVersion: '1.0.0',
    mcVersion: inst.mcVersion,
    loader: inst.loader.toLowerCase(),
    loaderVersion: inst.loaderVersion,
    configDir: configDir,
    resourcePacksDir: rpDir,
    shaderPacksDir: spDir,
    savesDir: savesDir,
    extraDirs: extraDirs,
    options: const InstancePackOptions(
      includeConfig: true,
      includeResourcePacks: true,
      includeShaderPacks: true,
    ),
  );
  if (!res.ok) {
    stdout.writeln('ERROR 打包失败: ${res.message}');
    exit(5);
  }
  _phase('pack', 1, '打包完成');

  // 产物结构核对：索引依赖、files 条数、overrides 内容。
  final bytes = File(outMrpack).lengthSync();
  final zip = ZipDecoder().decodeBytes(File(outMrpack).readAsBytesSync());
  final names = zip.files.map((f) => f.name.replaceAll('\\', '/')).toList();
  final idxEntry =
      zip.files.firstWhere((f) => f.name.replaceAll('\\', '/') == 'modrinth.index.json');
  final idx = jsonDecode(utf8.decode(idxEntry.content)) as Map<String, dynamic>;
  final filed = (idx['files'] as List).length;
  _result({
    'packedPath': outMrpack,
    'packedBytes': bytes,
    'entries': names.length,
    'overrides': names.where((n) => n.startsWith('overrides/')).length,
    'clientOverrides':
        names.where((n) => n.startsWith('client-overrides/')).length,
    'indexFiles': filed,
    'dependencies': jsonEncode(idx['dependencies']),
    'ok': true,
  });
}
