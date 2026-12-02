// 整合包汉化实机流水线：识别 → 解包 → 补下（依赖 + Mod）→ 汉化 → 重打包。
//
// 与 UI 里的 `_oneClickPipeline` 走同一套核心函数，只是脱离界面、可由
// harness 直接驱动。真实下载 610MB 级 Mod、真实调用翻译 API，不做 mock。
//
// 用法：
//   dart run tool/localize_smoke.dart <整合包路径> [选项]
//
// 选项：
//   --data-dir DIR        应用数据目录（默认 D:/MC 模组工坊/userdata）
//   --work-dir DIR        指定解包工作目录；给了就复用、不删、不解包
//   --game-dir DIR        必要依赖安装目录（默认 data-dir 的同级 installed 之外）
//   --skip-fetch          跳过补下（已有完整工作目录时只跑汉化+打包）
//   --include-optional    连 optional Mod 一起补下
//   --no-deps             不下载 Minecraft/加载器（完整包自带时用）
//   --api-key KEY         显式给 key（不给则从系统凭据库 DPAPI 读取）
//   --timeout SEC         整体超时（默认 1800）
//
// stdout 结构化前缀（供 harness Python 解析）：
//   PHASE <name> <ratio> <detail>
//   RESULT <key>=<value> ...
//   ERROR <message>
// 退出码：0 成功；2 参数/识别错误；3 补下失败；4 汉化失败；5 打包失败；6 超时。
import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart';
import 'package:mc_localizer_flutter/core/one_click_flow.dart';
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

/// 从 Windows 凭据文件（DPAPI 加密 JSON）读取 API Key。
/// 纯 Dart VM 用不了 Flutter 插件，这里直接调 CryptUnprotectData。
String? _readApiKeyFromSecureStorage() {
  final appData = Platform.environment['APPDATA'];
  if (appData == null || appData.isEmpty) return null;
  final file = File('$appData${Platform.pathSeparator}mc_localizer_flutter'
      '${Platform.pathSeparator}flutter_secure_storage.dat');
  if (!file.existsSync()) return null;
  try {
    final bytes = file.readAsBytesSync();
    final text = using((Arena alloc) {
      final blob = alloc<CRYPT_INTEGER_BLOB>();
      final ptr = alloc<Uint8>(bytes.length);
      ptr.asTypedList(bytes.length).setAll(0, bytes);
      blob.ref.cbData = bytes.length;
      blob.ref.pbData = ptr.cast();
      final plain = alloc<CRYPT_INTEGER_BLOB>();
      final ok = CryptUnprotectData(
        blob, nullptr, nullptr, nullptr, nullptr, 0, plain,
      );
      if (ok == 0) throw StateError('CryptUnprotectData failed ${GetLastError()}');
      final decoded = utf8.decode(plain.ref.pbData.asTypedList(plain.ref.cbData));
      LocalFree(plain.ref.pbData);
      return decoded;
    });
    final obj = jsonDecode(text) as Map<String, dynamic>;
    final key = obj['openai_api_key']?.toString() ?? '';
    return key.isEmpty ? null : key;
  } catch (_) {
    return null;
  }
}

Future<void> main(List<String> args) async {
  if (args.isEmpty || args.first.startsWith('--')) {
    stderr.writeln('用法：dart run tool/localize_smoke.dart <整合包路径> [选项]');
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
  var skipFetch = false;
  var includeOptional = false;
  var noDeps = false;
  var apiKey = '';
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
      case '--skip-fetch':
        skipFetch = true;
      case '--include-optional':
        includeOptional = true;
      case '--no-deps':
        noDeps = true;
      case '--api-key':
        apiKey = args[++i];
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
    _phase('unpack', 0.02, '识别整合包…');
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

    // ② 解包（给了 work-dir 就复用，不删不解压）。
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
      _phase('unpack', 1, '复用工作目录 $root');
    }
    _phase('unpack', 1, '解包就绪');

    // ③ 补下：依赖 + 缺失 Mod（与 UI 同款分析器）。
    var unresolved = 0;
    var fetchFailed = 0;
    if (!skipFetch) {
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

      // ③-a 必要依赖（Minecraft + 加载器）。完整包自带时分析器会判定 installed。
      if (!noDeps && report.hasMissingDependency && gameDir.isNotEmpty) {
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
            onProgress: (p) => _phase('fetch', 0.25 + p.ratio * 0.2, '${p.stage} ${p.done}/${p.total}'),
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
          final link = await resolveCfModLink(m.projectId, m.fileId, cache: cfCache);
          if (link == null) {
            unresolved++;
            final slug = await resolveCfSlug(m.projectId, cache: cfCache);
            stdout.writeln(
              'WARN 直链解析失败 CF #${m.projectId}/${m.fileId} ${m.label}'
              ' → 手动下载: ${cfFilePageUrl(m.projectId, m.fileId, slug: slug)}',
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
      _result({'resolvedLinks': resolved, 'unresolvedLinks': unresolved, 'downloadTasks': tasks.length});

      if (tasks.isNotEmpty) {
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
        _phase('fetch', 1, '补下完成：成功 ${tasks.length - fetchFailed}/${tasks.length}，解析失败 $unresolved');
      } else {
        _phase('fetch', 1, '无需补下 Mod');
      }
    } else {
      _phase('fetch', 1, '跳过补下（复用工作目录）');
    }

    // ④ 配置 + Key：优先显式参数，否则从 DPAPI 凭据库读。
    final cfg = AppConfig.loadFrom(dataDir);
    var key = apiKey;
    if (key.isEmpty) {
      key = _readApiKeyFromSecureStorage() ?? '';
    }
    if (key.isNotEmpty) cfg.engine.apiKey = key;
    cfg.useBuiltinGlossary = true;
    _result({
      'apiKeyReady': cfg.engine.apiKey.isNotEmpty,
      'backend': cfg.engine.baseUrl,
      'model': cfg.engine.model,
    });

    // ⑤ 汉化：扫描 + 翻译 + 内置汉化包（与 UI 同函数）。
    _phase('localize', 0, '扫描 Mod 与手册…');
    final result = await runModpackOneClickLocalize(
      cfg: cfg,
      unpackDir: root,
      gameVersion: info.mcVersion,
      onStage: (stage) => _phase('localize', switch (stage) {
        ModpackLocalizeStage.scanning => 0.05,
        ModpackLocalizeStage.translating => 0.1,
        ModpackLocalizeStage.exporting => 0.9,
        ModpackLocalizeStage.done => 1,
      }, modpackLocalizeStageLabel(stage)),
      onProgress: (done, total) => _phase(
        'localize',
        total > 0 ? 0.1 + done / total * 0.8 : 0.1,
        'Mod 词条 $done/$total',
      ),
      onManualScan: (books, ftbFiles, texts) =>
          _phase('localize', 0.08, '手册 $books 本 / 任务书 $ftbFiles 份 / 待译 $texts 条'),
      onManualProgress: (done, total) =>
          _phase('localize', total > 0 ? 0.1 + done / total * 0.8 : 0.1,
              '手册词条 $done/$total'),
    );
    if (!result.ok) {
      stdout.writeln('ERROR 汉化失败: ${result.error}');
      exit(4);
    }
    for (final w in result.warnings) {
      stdout.writeln('WARN $w');
    }
    _result({
      'localizedMods': result.modCount,
      'appliedKeys': result.appliedKeys,
      'rejectedKeys': result.rejectedKeys,
      'manualBooks': result.manualBooks,
      'manualFtbFiles': result.manualFtbFiles,
      'manualTexts': result.manualTexts,
      'resourcePack': result.packPath ?? '',
    });

    // ⑥ 重打包。
    final out = modpackLocalizedOutputPath(pack, info.kind);
    _phase('repack', 0, '重打包到 $out…');
    final (packedPath, msg) = await packModpack(
      root,
      out,
      kind: info.kind == ModpackKind.mrpack ? 'mrpack' : 'zip',
      index: info.index,
      progressCb: (done, total, phase) => _phase(
        'repack',
        total > 0 ? done / total : 0.05,
        '$phase $done/$total',
      ),
    );
    if (packedPath == null) {
      stdout.writeln('ERROR 重打包失败: $msg');
      exit(5);
    }
    final size = File(packedPath).lengthSync();
    _phase('repack', 1, '重打包完成');
    _result({
      'packedPath': packedPath,
      'packedBytes': size,
      'ok': true,
      'unresolved': unresolved,
      'fetchFailed': fetchFailed,
    });
    timeout.cancel();
  } on FileSystemException catch (e) {
    stdout.writeln('ERROR 文件系统错误: $e');
    exit(5);
  } catch (e) {
    stdout.writeln('ERROR $e');
    exit(5);
  } finally {
    if (timeout.isActive) timeout.cancel();
  }
}
