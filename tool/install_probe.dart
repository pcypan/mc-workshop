// 整合包「安装补下」实机探针：识别 → 解包 → 补下（依赖 + 缺失 Mod）。
//
// 与 UI 的整合包安装走同一套 PCL 式补下逻辑，只跑前半段，不翻译、不打包。
// 可由 harness 的 `probe install` 直接驱动，不做 mock。
//
// 用法：
//   dart run tool/install_probe.dart <整合包路径> [选项]
//
// 选项：
//   --data-dir DIR        应用数据目录（默认 D:/MC 模组工坊/userdata）
//   --work-dir DIR        指定解包工作目录；给了就复用、不删、不解包
//   --game-dir DIR        必要依赖安装目录
//   --include-optional    连 optional Mod 一起补下
//   --no-deps             不下载 Minecraft/加载器
//   --dry-run             只识别 + 分析 + 解析直链，不实际下载
//   --cf-api-key KEY      CurseForge API Key（默认读环境变量 CURSEFORGE_API_KEY）
//   --timeout SEC         整体超时（默认 1800）
//
// stdout 结构化前缀（供 harness Python 解析）：
//   PHASE <name> <ratio> <detail>
//   RESULT <key>=<value> ...
//   WARN <message>
//   ERROR <message>
// 退出码：0 成功；2 参数/识别/解包错误；3 补下失败；6 超时。
import 'dart:async';
import 'dart:io';

import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart';
import 'package:mc_localizer_flutter/launcher/download_manager.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:mc_localizer_flutter/launcher/net_engine.dart';

void _phase(String name, double ratio, String detail) {
  stdout.writeln('PHASE $name ${ratio.toStringAsFixed(3)} $detail');
}

void _result(Map<String, Object?> values) {
  final parts = values.entries.map((e) => '${e.key}=${e.value}');
  stdout.writeln('RESULT ${parts.join(' ')}');
}

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.first.startsWith('--')) {
    stderr.writeln('用法：dart run tool/install_probe.dart <整合包路径> [选项]');
    exit(2);
  }
  final pack = args.first;
  if (!File(pack).existsSync() && !Directory(pack).existsSync()) {
    stdout.writeln('ERROR 整合包不存在: $pack');
    exit(2);
  }

  var dataDir = r'D:\MC 模组工坊\userdata';
  var workDir = '';
  var gameDir = '';
  var includeOptional = false;
  var noDeps = false;
  var dryRun = false;
  var cfApiKey = cfApiKeyFromEnv();
  var timeoutSec = 1800;
  for (var i = 1; i < args.length; i++) {
    final a = args[i];
    switch (a) {
      case '--data-dir':
        dataDir = args[++i];
      case '--work-dir':
        workDir = args[++i];
      case '--game-dir':
        gameDir = args[++i];
      case '--include-optional':
        includeOptional = true;
      case '--no-deps':
        noDeps = true;
      case '--dry-run':
        dryRun = true;
      case '--cf-api-key':
        cfApiKey = args[++i].trim();
      case '--timeout':
        timeoutSec = int.tryParse(args[++i]) ?? 1800;
      default:
        stdout.writeln('ERROR 未知参数: $a');
        exit(2);
    }
  }

  final timeout = Timer(Duration(seconds: timeoutSec), () {
    stdout.writeln('ERROR 整体超时 ${timeoutSec}s');
    exit(6);
  });

  try {
    // ① 识别。
    _phase('detect', 0.02, '识别整合包…');
    final info = detectModpack(pack);
    if (!info.ok) {
      stdout.writeln('ERROR 识别失败: ${info.error}');
      exit(2);
    }
    _result({
      'pack': info.name,
      'kind': info.kindLabel,
      'mc': info.mcVersion,
      'loader': info.loader,
      'declaredMods': info.modCount,
    });

    // ② 解包（给了 work-dir 就复用）。
    final root = workDir.isNotEmpty
        ? workDir
        : modpackWorkDir(
            dataDir,
            info.name.isNotEmpty
                ? info.name
                : pack.split(RegExp(r'[\\/]')).last,
          );
    if (workDir.isEmpty) {
      _phase('unpack', 0.05, '后台解包到 $root…');
      final (_, msg, stats) = await unpackModpackWithRetry(pack, root);
      if (stats.files == 0 && !Directory('$root${Platform.pathSeparator}mods').existsSync()) {
        stdout.writeln('ERROR 解包失败: $msg');
        exit(2);
      }
    } else {
      _phase('unpack', 0.1, '复用工作目录 $root');
    }
    _phase('unpack', 1, '解包就绪');

    // ③ 补下：依赖 + 缺失 Mod（与 UI 同款分析器）。
    var unresolved = 0;
    var fetchFailed = 0;
    _phase('fetch', 0.02, '分析缺失资源…');
    final report = analyzeModpackResources(
      info: info,
      unpackDir: root,
      gameRoot: gameDir,
      archivePath: pack,
    );
    _result({
      'localMods': report.localModCount,
      'missingMods': report.mods.length,
      'optionalMods': report.optionalMods.length,
      'missingDeps': report.missingDependencies.length,
      'needResolve': report.needResolveCount,
    });

    // ③-a 必要依赖（Minecraft + 加载器）。
    if (!noDeps && report.hasMissingDependency && gameDir.isNotEmpty && !dryRun) {
      _phase('fetch', 0.05, '下载必要依赖…');
      final source = const DownloadSource();
      final versions = await fetchVersionManifest(source);
      final mcDep = report.missingDependencies.where((d) => d.kind == 'minecraft').toList();
      for (final dep in mcDep) {
        final rv = versions.where((v) => v.id == dep.version).toList();
        if (rv.isEmpty) {
          stdout.writeln('ERROR 版本清单没有 ${dep.version}');
          exit(3);
        }
        final target = rv.firstWhere((v) => v.isRelease, orElse: () => rv.first);
        await installVanilla(
          gameDir,
          target,
          source,
          onProgress: (p) =>
              _phase('fetch', 0.05 + p.ratio * 0.2, '原版 ${p.stage} ${p.done}/${p.total}'),
        );
      }
      for (final dep in report.missingDependencies.where((d) => d.kind != 'minecraft')) {
        _phase('fetch', 0.25, '安装 ${dep.label}…');
        final java = Platform.environment['JAVA_HOME'] != null
            ? '${Platform.environment['JAVA_HOME']}${Platform.pathSeparator}bin${Platform.pathSeparator}java.exe'
            : 'java';
        await installForgeLike(
          gameDir,
          mcVersion: info.mcVersion,
          loaderVersion: dep.version,
          javaPath: java,
          neoForge: dep.kind == 'neoforge',
          source: source,
          onProgress: (p) =>
              _phase('fetch', 0.25 + p.ratio * 0.2, '${p.stage} ${p.done}/${p.total}'),
        );
      }
    }

    // ③-b 缺失 Mod（mrpack 直链 / CF 解析），共用缓存，登记下载会话。
    final toFetch = <MissingModResource>[
      ...report.mods,
      if (includeOptional) ...report.optionalMods,
    ];
    final cfCache = CfLinkCache(
      '$dataDir${Platform.pathSeparator}cf_link_cache.json',
    );
    final tasks = <NetFile>[];
    final manualUrls = <String>[];
    var resolved = 0;
    final needResolve = toFetch
        .where((m) => !m.hasUrl && m.needsResolve &&
            (safeModpackTarget(root, m.relativePath) == null ||
                !File(safeModpackTarget(root, m.relativePath)!).existsSync()))
        .length;
    for (final m in toFetch) {
      final out = safeModpackTarget(root, m.relativePath);
      if (out == null || File(out).existsSync()) continue;
      if (m.hasUrl) {
        tasks.add(NetFile(
          DlSources.mod(m.urls.first),
          out,
          checker: FileChecker(actualSize: m.size, hash: m.sha1),
        ));
      } else if (m.needsResolve) {
        resolved++;
        _phase('fetch', 0.5 + (needResolve > 0 ? resolved / needResolve * 0.1 : 0.1),
            '解析直链 $resolved/$needResolve · ${m.label}');
        final link = await resolveCfModLink(
          m.projectId,
          m.fileId,
          cache: cfCache,
          apiKey: cfApiKey,
        );
        if (link == null) {
          unresolved++;
          final slug = await resolveCfSlug(
            m.projectId,
            apiKey: cfApiKey,
            cache: cfCache,
          );
          final pageUrl = cfFilePageUrl(m.projectId, m.fileId, slug: slug);
          manualUrls.add(pageUrl);
          stdout.writeln(
            'WARN 直链解析失败 CF #${m.projectId}/${m.fileId} ${m.label} → 手动下载: $pageUrl',
          );
          continue;
        }
        final realOut = safeModpackTarget(root, 'mods/${link.fileName}');
        if (realOut == null || File(realOut).existsSync()) continue;
        tasks.add(NetFile(
          DlSources.mod(link.url),
          realOut,
          checker: FileChecker(actualSize: link.size),
        ));
      }
    }
    _result({
      'resolvedLinks': resolved,
      'unresolvedLinks': unresolved,
      'downloadTasks': tasks.length,
      'manualUrls': manualUrls.join(','),
      'dryRun': dryRun,
    });

    var downloadedBytes = 0;
    if (dryRun) {
      _phase('fetch', 1, '干跑完成：待下载 ${tasks.length} 个，解析失败 $unresolved');
    } else if (tasks.isNotEmpty) {
      _phase('fetch', 0.6, '下载 ${tasks.length} 个 Mod…');
      final session = await DownloadManager.instance.runNetTask(
        '整合包 Mod（${tasks.length} 个）',
        tasks,
        onProgress: (p) => _phase(
          'fetch',
          0.6 + (p.total > 0 ? p.done / p.total * 0.4 : 0),
          '下载 Mod ${p.done}/${p.total}',
        ),
      );
      fetchFailed = session.failedFiles;
      for (final task in tasks) {
        final file = File(task.localPath);
        if (file.existsSync()) downloadedBytes += file.lengthSync();
      }
      _phase('fetch', 1, '补下完成：成功 ${tasks.length - fetchFailed}/${tasks.length}，解析失败 $unresolved');
    } else {
      _phase('fetch', 1, '无需补下 Mod');
    }

    final ok = fetchFailed == 0;
    _result({
      'ok': ok,
      'downloaded': tasks.length - fetchFailed,
      'failed': fetchFailed,
      'unresolved': unresolved,
      'downloadedBytes': downloadedBytes,
    });
    timeout.cancel();
    exit(ok ? 0 : 3);
  } catch (e) {
    timeout.cancel();
    stdout.writeln('ERROR 补下探针异常: $e');
    exit(3);
  }
}
