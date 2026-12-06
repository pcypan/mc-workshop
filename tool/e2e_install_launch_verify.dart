// 真实「打包 → 安装 → 启动」闭环验证。
//
// 与 e2e_chain_verify.dart 的区别：那份脚本的阶段 3 是自己写的模拟解包
// （_installLikeThirdParty），只验证了文件数量比对，**没有走工坊真实
// 安装器，也没有启动过游戏**。这份脚本补齐最后两环：
//
//   阶段 A  用 1.7.25 的 exportGameInstancePack 从真实实例产出标准 mrpack
//   阶段 B  用工坊**真实安装器** installSelfContainedModpack 装到独立目录
//          （走 readPackRequirement → 复制/下载游戏本体 → 安装加载器
//            → installModpack → _installMrpackBytes → 解 overrides）
//   阶段 C  用**真实启动器** buildLaunchPlan + GameRunner 启动装好的实例，
//          等到进入主菜单。判定信号：stdout 里的 FANCYMENU 渲染
//          （DeceasedCraft 的自定义主菜单）**或** KubeJS 客户端日志里的
//          「Client resource reload complete!」（主菜单资源就绪的权威标志）。
//
// 重要：DeceasedCraft 是 307 Mod 的重型整合包，启动需要
// **Java 17 + 至少 8GB 堆**。用 Java 21 + 4GB 会起 Mod 但起不到主菜单。
//
// 用法：
//   dart run tool/e2e_install_launch_verify.dart [实例 id] [超时秒数]
//
// 默认实例：DeceasedCraft_Beta（MC 1.20.1 + Forge 47.4.0）
// 退出码：0 = 全链路通过；1 = 打包失败；2 = 安装失败；3 = 启动失败/超时。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/game_instance_pack.dart';
import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart'
    show resourceDirForPacking, scanInstances;
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

const mcDir = r'D:\MC 模组工坊\.minecraft';

Future<void> main(List<String> args) async {
  final instId = args.isNotEmpty ? args[0] : 'DeceasedCraft_Beta';
  final timeout = args.length > 1 ? (int.tryParse(args[1]) ?? 600) : 600;
  final sep = Platform.pathSeparator;
  // 复用模式：--reuse=<安装目录> 直接用上次装好的实例，跳过重装，
  // 便于反复调整启动参数时快速验证。
  final reuseArg = args.where((a) => a.startsWith('--reuse=')).firstOrNull;

  // ---------------- 阶段 A：打包 ----------------
  print('=== 阶段 A：从真实实例打包成标准 mrpack ===');
  final instRoot = '$mcDir${sep}versions$sep$instId';
  if (!Directory(instRoot).existsSync()) {
    stderr.writeln('实例不存在：$instRoot');
    exit(1);
  }
  final modsDir = resourceDirForPacking(mcDir, instId, 'mods');
  final configDir = resourceDirForPacking(mcDir, instId, 'config');
  final rpDir = resourceDirForPacking(mcDir, instId, 'resourcepacks');
  final spDir = resourceDirForPacking(mcDir, instId, 'shaderpacks');
  final savesDir = resourceDirForPacking(mcDir, instId, 'saves');

  final extraDirs = <String, String>{};
  for (final sub in kInstancePackAutoDirs) {
    final p = resourceDirForPacking(mcDir, instId, sub);
    if (p.isEmpty || !Directory(p).existsSync()) continue;
    extraDirs[sub] = p;
  }
  print('  实例     : $instId');
  print('  mods     : $modsDir');
  print('  自动携带 : ${extraDirs.keys.join(", ")}');

  final tmp = Directory.systemTemp.createTempSync('mcws_e2e_');
  final outMrpack = '${tmp.path}${sep}${instId}_e2e.mrpack';
  if (reuseArg != null) {
    // 复用模式：不需要重打包，产物已存在。
    print('  跳过打包（复用模式）');
  } else {
    final res = await exportGameInstancePack(
      modsDir: modsDir,
      outputPath: outMrpack,
      name: instId,
      packVersion: '1.0.0',
      mcVersion: '1.20.1',
      loader: 'forge',
      loaderVersion: '47.4.0',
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
    print('  打包结果 : ok=${res.ok} ${res.message}');
    if (!res.ok) exit(1);

    // 产物结构自检
    final zip = ZipDecoder().decodeBytes(File(outMrpack).readAsBytesSync());
    final names = zip.files.map((f) => f.name.replaceAll('\\', '/')).toList();
    final inOverrides =
        names.where((n) => n.startsWith('overrides/')).length;
    print('  产物条目 : ${names.length}（其中 overrides/ 下 $inOverrides 个）');
    print('  根目录   : ${names.where((n) => !n.contains("/")).join(", ")}');
    final idx = jsonDecode(
      utf8.decode(
        zip.files
            .firstWhere(
              (f) => f.name.replaceAll('\\', '/') == 'modrinth.index.json',
            )
            .content,
      ),
    ) as Map<String, dynamic>;
    print('  索引依赖 : ${jsonEncode(idx["dependencies"])}');
  }

  // ---------------- 阶段 B：真实安装器安装 ----------------
  print('\n=== 阶段 B：用工坊真实安装器安装 ===');
  final installRoot = reuseArg != null
      ? reuseArg.substring('--reuse='.length)
      : '${tmp.path}${sep}installed';
  Directory(installRoot).createSync(recursive: true);

  void stage(String s, int done, int total, String msg) {
    print('  [$s] $done/$total $msg');
  }

  SelfContainedResult? installRes;
  final javaPath = _findJava();
  if (javaPath == null) {
    stderr.writeln('  找不到 Java');
    exit(3);
  }
  print('  Java : $javaPath');
  if (reuseArg != null) {
    // 复用已有安装结果：直接找实例，跳过安装。
    final target = Directory(installRoot).listSync().whereType<Directory>().firstWhere(
          (d) => d.path.split(Platform.pathSeparator).last == 'DeceasedCraft_Beta',
          orElse: () => Directory(installRoot),
        );
    installRes = SelfContainedResult(
      fileCount: 0,
      name: 'DeceasedCraft_Beta',
      targetDir: target.path,
      source: GameRootSource.reused,
    );
    print('  复用已装目录：${target.path}');
  } else {
    try {
      installRes = await installSelfContainedModpack(
        outMrpack,
        installRoot,
        // 搜索源：本机游戏根（用于复用已装的 1.20.1 + Forge 47.4.0，
        // 避免重新下载 600MB 原版资源）。
        searchRoots: [mcDir],
        dataDir: r'D:\MC 模组工坊\userdata',
        // 显式给 javaPath：安装器否则要去扫注册表找 Java（java_runtime.dart
        // 里的 `reg query`），在受限环境下会被拦掉。UI 侧同样是显式传的。
        javaPath: javaPath,
        onStage: stage,
      );
    } catch (e) {
      stderr.writeln('  安装异常：$e');
      exit(2);
    }
  }
  final target = installRes.targetDir;
  print('  安装完成 : ${installRes.fileCount} 个文件 → $target');
  print('  游戏来源 : ${installRes.source.name}');

  // 装完的实例目录结构
  final insts = scanInstances(target);
  print('  装完实例 : ${insts.map((e) => "${e.id}(mc=${e.mcVersion},"
      "loader=${e.loader} ${e.loaderVersion}, 可启动=${e.launchable})").join("; ")}');
  if (insts.isEmpty) {
    stderr.writeln('  安装后没有可用实例');
    exit(2);
  }
  final launchInst = insts.firstWhere(
    (e) => e.launchable,
    orElse: () => insts.first,
  );

  // 内容核对：mods 数量 + 关键目录
  int countAll(String p) {
    final d = Directory(p);
    if (!d.existsSync()) return 0;
    return d.listSync(recursive: true).whereType<File>().length;
  }

  final origMods = countAll('$instRoot${sep}mods');
  final newMods = countAll('$target${sep}mods');
  print('  mods 文件: 原 $origMods / 装完 $newMods');
  for (final sub in const [
    'config',
    'kubejs',
    'defaultconfigs',
    'customnpcs',
    'tacz',
    'resourcepacks',
  ]) {
    final a = countAll('$instRoot${sep}$sub');
    final b = countAll('$target${sep}$sub');
    print('  ${a == b ? "OK " : "差异"} $sub: 原 $a / 装完 $b');
  }
  // shaderpacks 单独比：游戏首次运行会把整合包里的光影**解压**到
  // shaderpacks/ 下（0EuphoriaPatches 等 30+ 个目录），装完数量必然大于
  // 原实例。这是运行时产物，不是打包遗漏，故只做提示不比对。
  final origSh = countAll('$instRoot${sep}shaderpacks');
  final newSh = countAll('$target${sep}shaderpacks');
  print('  提示 shaderpacks: 原 $origSh / 装完 $newSh'
      '（差值为游戏运行时解压的光影，非打包差异）');

  // ---------------- 阶段 C：真实启动 ----------------
  print('\n=== 阶段 C：真实启动装好的实例 ===');
  print('  Java : $javaPath');

  final plan = buildLaunchPlan(
    LaunchSettings(
      minecraftDir: target,
      versionId: launchInst.id,
      username: 'Steve',
      javaPath: javaPath,
      maxMemoryMb: 10240,
      minMemoryMb: 4096,
      gameDirectory: target,
      width: 1280,
      height: 720,
    ),
  );
  print('  主类   : ${plan.mainClass}');
  print('  缺失文件: ${plan.missingFiles.length}');
  if (!plan.ready) {
    for (final m in plan.missingFiles.take(10)) {
      print('    MISS $m');
    }
    exit(3);
  }

  final runner = GameRunner();
  var reachedMenu = false;
  var sawBackend = false;
  var sawMods = false;
  final errors = <String>[];
  // stdout 全量存盘：MC 的主菜单判定信号（Sound engine started 等）
  // 不一定出现在 stderr 里，事后要能翻。
  // 这里用内存缓冲而不是 openWrite()：runner.dispose() 会关闭进程，
  // 之后仍可能有尾行事件到达，直接往已关闭的 sink 写会抛
  // "StreamSink is bound to a stream"，把结论冲掉。
  final stdoutBuf = <String>[];
  runner.output.listen((line) {
    stdoutBuf.add(line);
    if (stdoutBuf.length > 20000) stdoutBuf.removeAt(0);
    if (line.contains('Backend library:')) sawBackend = true;
    if (line.contains('Loading Minecraft') ||
        line.contains('ModLauncher running') ||
        line.contains('Launching target')) {
      sawMods = true;
    }
    if (line.contains('Sound engine started') ||
        line.contains('OpenAL initialized') ||
        line.contains('Narrator library') ||
        line.contains('Created: 1024x512 textures-atlas') ||
        // DeceasedCraft 用 FancyMenu 做自定义主菜单，它开始渲染纹理即代表
        // 已进主菜单。MC 1.20.1 离线启动时 `Sound engine started` 等信号
        // 不一定出现在 stdout（LWJGL 的初始化日志走别的通道）。
        line.contains('FANCYMENU')) {
      reachedMenu = true;
    }
    if (line.contains('Exception') ||
        line.contains('Caused by') ||
        line.contains('ERROR]') ||
        line.contains('Failed to start') ||
        line.contains('Could not find')) {
      errors.add(line.length > 260 ? '${line.substring(0, 260)}…' : line);
    }
  });

  // KubeJS 客户端日志里的「资源重载完成」是主菜单就绪的权威标志
  // （1.7.22 实测成功那次同样是这条）。
  // 它不进 stdout，必须单独盯实例目录下的 logs/kubejs/client.log。
  final kubeLog = File('$target${sep}logs${sep}kubejs${sep}client.log');
  var sawKubeReload = false;
  bool kubeReloaded() {
    if (!kubeLog.existsSync()) return false;
    try {
      return kubeLog.readAsStringSync().contains('Client resource reload complete');
    } catch (_) {
      return false;
    }
  }

  final resultFuture = runner.launch(plan);
  final deadline = DateTime.now().add(Duration(seconds: timeout));
  while (DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(seconds: 2));
    if (!sawKubeReload) sawKubeReload = kubeReloaded();
    if (reachedMenu || sawKubeReload) break;
    if (!runner.running) break;
  }
  // 收尾再确认一次：判定信号可能在最后一次轮询之后才落盘。
  if (!sawKubeReload) sawKubeReload = kubeReloaded();
  final menuReached = reachedMenu || sawKubeReload;

  if (menuReached) {
    print('\n  >>> 已进入主菜单，5 秒后结束游戏');
    await Future<void>.delayed(const Duration(seconds: 5));
    await runner.stop();
  } else if (runner.running) {
    print('\n  >>> 超时 ${timeout}s 仍未进主菜单，结束游戏');
    await runner.stop();
  }

  final result = await resultFuture.timeout(
    const Duration(seconds: 60),
    onTimeout: () => const GameResult(
      exitCode: -99,
      duration: Duration.zero,
      crashed: true,
      crashReportPath: null,
      tail: '等待进程退出超时',
    ),
  );

  print('\n=== 结果 ===');
  print('  进主菜单 : $menuReached'
      '（stdout信号=$reachedMenu / KubeJS资源重载=$sawKubeReload）');
  print('  LWJGL    : $sawBackend');
  print('  Mod 加载 : $sawMods');
  print('  退出码   : ${result.exitCode}  崩溃: ${result.crashed}');
  if (result.crashReportPath != null) {
    print('  崩溃报告 : ${result.crashReportPath}');
  }
  if (errors.isNotEmpty) {
    print('  错误行 (${errors.length}):');
    for (final e in errors.take(15)) {
      print('    $e');
    }
  }

  runner.dispose();
  final stdoutFile = File(
    '${Directory.systemTemp.path}${Platform.pathSeparator}mcws_launch_stdout.log',
  );
  stdoutFile.writeAsStringSync(stdoutBuf.join('\n'));
  print('  stdout 全量: ${stdoutFile.path}');
  exit(menuReached ? 0 : 3);
}

String? _findJava() {
  // Forge 1.20.1 的权威环境是 Java 17（1.7.22 实测成功那次用的就是
  // jdk-17.0.6.10-hotspot）。用 Java 21 会起 Mod 但起不到主菜单。
  final candidates = <String>[
    r'C:\Program Files\Microsoft\jdk-17.0.6.10-hotspot\bin\java.exe',
    r'D:\MC 模组工坊\userdata\java\jdk-21\jdk-21.0.13+9\bin\java.exe',
    r'D:\MC 模组工坊\userdata\java\jdk-25\jdk-25.0.5.1+2\bin\java.exe',
  ];
  for (final c in candidates) {
    if (File(c).existsSync()) return c;
  }
  // 扫一下 userdata\java
  final root = Directory(r'D:\MC 模组工坊\userdata\java');
  if (root.existsSync()) {
    final jars = root
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('bin${Platform.pathSeparator}java.exe'))
        .toList();
    if (jars.isNotEmpty) return jars.first.path;
  }
  return null;
}
