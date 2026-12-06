/// 游戏实例 → 整合包导出（纯 Dart，逻辑与 UI / 网络解耦）。
///
/// 与 `modrinth_pack_export.dart` 的区别：
/// - 那个只认一份扁平的 `sourceInstanceDir`（mods / config 都在其下）；
/// - 本模块面向「版本管理列表里的一个游戏实例」，mods / config / 资源包 /
///   光影 / 存档可能按版本隔离落在不同目录，调用方把真实路径传进来，
///   本模块只负责按 mrpack 规范拼 zip，便于纯 Dart 单测。
///
/// 产物结构（标准 mrpack，本工具与 HMCL / PCL CE / Modrinth App 均可安装）：
///   modrinth.index.json          标准索引（files 空，文件全在 overrides）
///   modrinth.toml                mrpack 规范要求的包描述文件
///   mcworkshop-share.json        本工具私有清单（指纹，供分享增量比对）
///   overrides/mods/*.jar         Mod（含 .jar.disabled，保留禁用态）
///   overrides/config/**          配置（可选）
///   overrides/resourcepacks/**   资源包（可选）
///   overrides/shaderpacks/**     光影（可选）
///   overrides/saves/**           存档（可选，默认不含）
///   overrides/<整合包数据>/**    KubeJS / 默认配置 / 整合包数据（自动携带）
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart' show ZipFileEncoder;
import 'package:crypto/crypto.dart' show sha1, Digest;

import 'modpack.dart' show mrpackIndex, mrpackToml;
import 'modpack_share.dart'
    show ModFingerprint, ShareManifest, shareManifestName;
import 'zip_path_guard.dart' show isSafeRelativeZipPath;

/// 导出时可选包含的目录类型。
class InstancePackOptions {
  const InstancePackOptions({
    this.includeConfig = true,
    this.includeResourcePacks = false,
    this.includeShaderPacks = false,
    this.includeSaves = false,
  });

  final bool includeConfig;
  final bool includeResourcePacks;
  final bool includeShaderPacks;
  final bool includeSaves;
}

/// 标准 mrpack **自动携带**的整合包数据目录（实例内子目录名）。
///
/// 这些目录是整合包的组成部分，漏掉会让接收方的游戏功能残缺：
/// - `kubejs`：KubeJS 脚本，整合包玩法逻辑的核心载体（缺了游戏能进，
///   但整合包自定义机制全部失效）；
/// - `defaultconfigs`：Forge 默认配置，mod 首次启动据此生成 config，
///   缺了会直接改变 mod 行为；
/// - `customnpcs` / `tacz`：自定义 NPC 与枪械数据；
/// - `data` / `datapacks` / `global_packs`：数据包与全局资源包；
/// - `patchouli_books`：附魔书；`schematics`：投影文件；
/// - `fancymenu_data`：菜单布局数据。
///
/// 口径与安装端 `_slimPackBytes` 的展平包白名单保持一致：安装端认这些
/// 目录，导出端却产不出来，属于同一份清单的两端不对齐。
const List<String> kInstancePackAutoDirs = [
  'kubejs',
  'defaultconfigs',
  'customnpcs',
  'tacz',
  'data',
  'datapacks',
  'global_packs',
  'patchouli_books',
  'schematics',
  'fancymenu_data',
];

/// 导出结果。
class InstancePackResult {
  const InstancePackResult({
    required this.ok,
    required this.message,
    this.path = '',
    this.modCount = 0,
    this.fileCount = 0,
    this.sizeBytes = 0,
  });

  final bool ok;
  final String message;
  final String path;
  final int modCount;
  final int fileCount;
  final int sizeBytes;
}

/// 分块计算文件 sha1：整包可达数百 MB，逐文件读进内存再哈希会顶到
/// 内存峰值（mods + config 一起时尤其明显）。这里按流读取、算完即释放。
Future<String> _sha1OfFile(File f) async {
  final sink = _DigestCollector();
  final chunked = sha1.startChunkedConversion(sink);
  try {
    await for (final chunk in f.openRead()) {
      chunked.add(chunk);
    }
    chunked.close();
  } catch (_) {
    return '';
  }
  return sink.value?.toString() ?? '';
}

class _DigestCollector implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// TOML 基本字符串转义（`modrinth.toml` 用）。
String _tomlEscape(String s) =>
    s.replaceAll('\\', '\\\\').replaceAll('"', '\\"').replaceAll('\n', ' ');

/// 生成 mrpack 规范要求的 `modrinth.toml`。
///
/// `modrinth.index.json` 是索引，但 Modrinth App 等工具还要读
/// `modrinth.toml` 才能识别包的名称 / 版本 / 游戏类型；缺这个文件，
/// 部分启动器会判定「这不是有效的 mrpack」。
String _mrpackToml(String name, String packVersion) =>
    'formatVersion = 1\n'
    'name = "${_tomlEscape(name)}"\n'
    'version = "${_tomlEscape(packVersion)}"\n'
    'game = "minecraft"\n';

/// mrpack 的 `dependencies`：**必须写真实版本**。
///
/// 写成 `'*'` 会让安装器无法定位游戏版本——本工具自己的 `installMrpack` 会直接抛
/// 「整合包需要 Minecraft *」；HMCL / PCL CE / Modrinth App 也会装成空壳。
Map<String, String> _dependencies(
  String loader,
  String mcVersion,
  String loaderVersion,
) {
  final l = loader.toLowerCase();
  final mc = mcVersion.trim();
  final lv = loaderVersion.trim();
  final deps = <String, String>{
    'minecraft': mc.isEmpty ? 'latest' : mc,
  };
  // 拿不到具体 loader 版本时宁可不写该键：启动器会提示用户自行装加载器，
  // 比写一个查不到的版本号（导致安装失败）安全。
  if (lv.isNotEmpty) {
    if (l.contains('neo')) {
      deps['neoforge'] = lv;
    } else if (l.contains('forge')) {
      deps['forge'] = lv;
    } else if (l.contains('fabric')) {
      deps['fabric-loader'] = lv;
    } else if (l.contains('quilt')) {
      deps['quilt-loader'] = lv;
    }
  }
  return deps;
}

/// 把 [dir] 下的普通文件加入压缩包，路径前缀为 `overrides/<sub>/`。
///
/// 返回加入的文件数。[fingerprints] 非空时同时记录 mod 指纹（相对 mods 目录）。
/// 跳过点文件（`.DS_Store` 等）与不安全路径（zip-slip 防御）。
///
/// 用 [ZipFileEncoder] 流式写入：整包体积可达数百 MB，一次性编码进内存
/// 会让峰值内存翻三倍以上，低配机器直接 OOM。
Future<int> _addDirectory({
  required ZipFileEncoder encoder,
  required String dir,
  required String sub,
  List<ModFingerprint>? fingerprints,
}) async {
  final root = Directory(dir);
  if (!root.existsSync()) return 0;
  List<FileSystemEntity> entries;
  try {
    entries = root.listSync(recursive: true);
  } catch (_) {
    return 0;
  }
  var count = 0;
  for (final e in entries) {
    if (e is! File) continue;
    final name = e.uri.pathSegments.isEmpty ? '' : e.uri.pathSegments.last;
    if (name.isEmpty || name.startsWith('.')) continue;
    final rel = e.path
        .substring(root.path.length)
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'^[/\\]+'), '');
    if (!isSafeRelativeZipPath(rel)) continue;
    try {
      if (fingerprints != null) {
        final digest = await _sha1OfFile(e);
        encoder.addFileSync(e, 'overrides/$sub/$rel');
        fingerprints.add(
          ModFingerprint(path: rel, sha1: digest, size: e.lengthSync()),
        );
      } else {
        encoder.addFileSync(e, 'overrides/$sub/$rel');
      }
      count++;
    } catch (_) {
      // 单个文件读失败（占用 / 权限）不中断整包导出。
    }
    // 让出事件循环，避免大目录时界面卡住。
    await Future<void>.delayed(Duration.zero);
  }
  return count;
}

/// 把一个游戏实例打包成标准 mrpack。
///
/// [modsDir] 必填且必须存在 `.jar`；其余目录按 [options] 决定。
/// [versionId] 写进索引的 `versionId`，[name] / [packVersion] 用于展示。
///
/// [extraDirs] 是额外要携带的目录（键 = 实例内子目录名，值 = 真实路径），
/// 落盘到 `overrides/<键>/`。调用方通常传 [kInstancePackAutoDirs] 的解析结果，
/// 把 KubeJS 脚本、Forge 默认配置、整合包数据一起带走。
Future<InstancePackResult> exportGameInstancePack({
  required String modsDir,
  required String outputPath,
  required String name,
  required String packVersion,
  required String mcVersion,
  required String loader,
  /// 加载器具体版本（如 `21.1.19`）。留空则索引里不写该加载器键。
  String loaderVersion = '',
  String configDir = '',
  String resourcePacksDir = '',
  String shaderPacksDir = '',
  String savesDir = '',
  Map<String, String> extraDirs = const {},
  InstancePackOptions options = const InstancePackOptions(),
  void Function(int done, int total, String phase)? progressCb,
}) async {
  ZipFileEncoder? encoder;
  try {
    final mods = Directory(modsDir);
    if (!mods.existsSync()) {
      return const InstancePackResult(ok: false, message: '找不到 mods 目录');
    }
    final jarFiles = mods
        .listSync(recursive: true)
        .whereType<File>()
        .where(
          (f) => f.path.toLowerCase().endsWith('.jar') ||
              f.path.toLowerCase().endsWith('.jar.disabled'),
        )
        .toList();
    if (jarFiles.isEmpty) {
      return const InstancePackResult(
        ok: false,
        message: 'mods 目录没有可导出的 .jar',
      );
    }

    // 待打包的附加目录：(子目录名 → 真实路径)。不存在或为空则跳过。
    final extras = <String, String>{};
    for (final entry in extraDirs.entries) {
      final sub = entry.key.trim();
      final path = entry.value.trim();
      if (sub.isEmpty || path.isEmpty) continue;
      if (!Directory(path).existsSync()) continue;
      extras[sub] = path;
    }

    // 进度总数按真实文件数统计：目录里有多少文件就算多少，
    // 否则进度条会长期停在「Mod 打包中」不动。
    var total = jarFiles.length;
    for (final path in extras.values) {
      try {
        total += Directory(path)
            .listSync(recursive: true)
            .whereType<File>()
            .length;
      } catch (_) {}
    }
    if (options.includeConfig && configDir.trim().isNotEmpty) {
      total += _countFiles(configDir);
    }
    if (options.includeResourcePacks && resourcePacksDir.trim().isNotEmpty) {
      total += _countFiles(resourcePacksDir);
    }
    if (options.includeShaderPacks && shaderPacksDir.trim().isNotEmpty) {
      total += _countFiles(shaderPacksDir);
    }
    if (options.includeSaves && savesDir.trim().isNotEmpty) {
      total += _countFiles(savesDir);
    }

    final outFile = File(outputPath);
    outFile.parent.createSync(recursive: true);
    final zip = ZipFileEncoder()..create(outputPath, level: 6);
    encoder = zip;

    final fingerprints = <ModFingerprint>[];
    var fileCount = 0;

    progressCb?.call(0, total, '正在打包 Mod');
    for (var i = 0; i < jarFiles.length; i++) {
      final e = jarFiles[i];
      final rel = e.path
          .substring(mods.path.length)
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'^[/\\]+'), '');
      if (!isSafeRelativeZipPath(rel)) continue;
      try {
        final digest = await _sha1OfFile(e);
        zip.addFileSync(e, 'overrides/mods/$rel');
        fingerprints.add(
          ModFingerprint(path: rel, sha1: digest, size: e.lengthSync()),
        );
        fileCount++;
      } catch (_) {}
      if (i % 12 == 11) {
        progressCb?.call(i + 1, total, '正在打包 Mod');
        await Future<void>.delayed(Duration.zero);
      }
    }
    progressCb?.call(jarFiles.length, total, '正在打包 Mod');

    var done = jarFiles.length;
    if (options.includeConfig && configDir.trim().isNotEmpty) {
      progressCb?.call(done, total, '正在打包配置');
      fileCount += await _addDirectory(
        encoder: zip,
        dir: configDir,
        sub: 'config',
      );
      done = fileCount;
    }
    if (options.includeResourcePacks && resourcePacksDir.trim().isNotEmpty) {
      progressCb?.call(done, total, '正在打包资源包');
      fileCount += await _addDirectory(
        encoder: zip,
        dir: resourcePacksDir,
        sub: 'resourcepacks',
      );
      done = fileCount;
    }
    if (options.includeShaderPacks && shaderPacksDir.trim().isNotEmpty) {
      progressCb?.call(done, total, '正在打包光影');
      fileCount += await _addDirectory(
        encoder: zip,
        dir: shaderPacksDir,
        sub: 'shaderpacks',
      );
      done = fileCount;
    }
    if (options.includeSaves && savesDir.trim().isNotEmpty) {
      progressCb?.call(done, total, '正在打包存档');
      fileCount += await _addDirectory(
        encoder: zip,
        dir: savesDir,
        sub: 'saves',
      );
      done = fileCount;
    }
    // 整合包数据目录（KubeJS / 默认配置 / 整合包数据…）。
    for (final e in extras.entries) {
      progressCb?.call(done, total, '正在打包 ${e.key}');
      fileCount += await _addDirectory(
        encoder: zip,
        dir: e.value,
        sub: e.key,
      );
      done = fileCount;
    }

    final idx = <String, dynamic>{
      'formatVersion': 1,
      'game': 'minecraft',
      'versionId': packVersion,
      'name': name,
      'summary': '由 MC 模组工坊导出的游戏实例整合包',
      'files': const [],
      'dependencies': _dependencies(loader, mcVersion, loaderVersion),
    };
    final idxBytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(idx));
    zip.addArchiveFile(ArchiveFile(mrpackIndex, idxBytes.length, idxBytes));

    // mrpack 规范要求的包描述文件：Modrinth App 等工具靠它识别包类型。
    final tomlBytes = utf8.encode(_mrpackToml(name, packVersion));
    zip.addArchiveFile(
      ArchiveFile(mrpackToml, tomlBytes.length, tomlBytes),
    );

    final manifest = ShareManifest(
      name: name,
      packVersion: packVersion,
      mcVersion: mcVersion,
      loader: loader,
      createdAt: DateTime.now().toIso8601String(),
      description: '游戏实例打包导出',
      files: fingerprints,
    );
    final mBytes = utf8.encode(
      const JsonEncoder.withIndent('  ').convert(manifest.toJson()),
    );
    zip.addArchiveFile(ArchiveFile(shareManifestName, mBytes.length, mBytes));

    progressCb?.call(total, total, '正在写入压缩包');
    await zip.close();
    encoder = null;

    final size = outFile.existsSync() ? outFile.lengthSync() : 0;
    return InstancePackResult(
      ok: true,
      message: '已导出 $fileCount 个文件'
          '（${(size / 1024 / 1024).toStringAsFixed(1)} MB）',
      path: outputPath,
      modCount: fingerprints.length,
      fileCount: fileCount,
      sizeBytes: size,
    );
  } catch (e) {
    return InstancePackResult(ok: false, message: '打包失败：$e');
  } finally {
    if (encoder != null) {
      try {
        await encoder.close();
      } catch (_) {}
    }
  }
}

/// 统计目录下的普通文件数（忽略读取失败）。
int _countFiles(String dir) {
  try {
    final d = Directory(dir);
    if (!d.existsSync()) return 0;
    return d.listSync(recursive: true).whereType<File>().length;
  } catch (_) {
    return 0;
  }
}

/// 完整包（解压即玩）默认排除的顶层目录。
///
/// 日志 / 崩溃报告 / 截图 / 下载缓存没有分享价值；`PCL`、`userdata`、`local`
/// 是启动器私有配置（可能含账号、皮肤缓存），一律不带。
const Set<String> kFullPackExcludedDirs = {
  'logs',
  'crash-reports',
  'screenshots',
  'downloads',
  'pcl',
  'userdata',
  'local',
  '.git',
  '.vscode',
  '.idea',
};

/// 完整包里必须排除的文件：账号凭据、玩家缓存、服务器列表、历史记录、
/// 以及 `mods.zip` 这类与 `mods/` 重复的备份。
bool isExcludedFullPackFile(String name) {
  final n = name.toLowerCase();
  if (n.endsWith('.log')) return true;
  if (n.startsWith('hs_err_pid') || n.startsWith('replay_pid')) return true;
  const exact = {
    'launcher_accounts.json',
    'launcher_profiles.json',
    'launcher_profiles_microsoft_store.json',
    'usercache.json',
    'usernamecache.json',
    'servers.dat',
    'servers.dat_old',
    'command_history.txt',
    'mods.zip',
    '.ds_store',
    'thumbs.db',
  };
  return exact.contains(n);
}

/// 把整个游戏实例目录打成「解压即玩」完整包（含 libraries / versions / assets）。
///
/// 与 [exportGameInstancePack] 的定位区别：
/// - mrpack 是**标准分享包**，只含 mods/配置，游戏本体由启动器按索引下载；
/// - 完整包把实例目录原样压缩，别人解压后用启动器指向该目录即可直接进游戏，
///   适合「不会装整合包」的玩家，代价是体积大（常见 1~2 GB）。
///
/// 流式写入（[ZipFileEncoder]），不把整包读进内存；自动排除日志、截图、
/// 账号凭据等隐私文件。
Future<InstancePackResult> exportFullInstancePack({
  required String instanceRoot,
  required String outputPath,
  required String name,
  bool includeSaves = false,
  String readmeText = '',
  void Function(int done, int total, String phase)? progressCb,
}) async {
  File? readmeTmp;
  ZipFileEncoder? enc;
  try {
    final root = Directory(instanceRoot);
    if (!root.existsSync()) {
      return const InstancePackResult(ok: false, message: '实例目录不存在');
    }

    // ---- 1. 先遍历收集待打包文件（排除规则在遍历期生效，省一次扫描）----
    final files = <File>[];
    void scan(Directory dir, int depth) {
      List<FileSystemEntity> entries;
      try {
        entries = dir.listSync(followLinks: false);
      } catch (_) {
        return;
      }
      for (final e in entries) {
        // 注意：Directory 的 uri 带尾部斜杠，pathSegments.last 会是空串，
        // 用它取名字会把整个目录当成空名跳过。统一按路径分隔符取末段。
        final base = e.path.split(Platform.pathSeparator).last;
        if (base.isEmpty || base.startsWith('.')) continue;
        if (e is Directory) {
          final low = base.toLowerCase();
          // 排除目录在所有层级生效：versions/<id>/logs、screenshots/2026
          // 这类嵌套目录同样是日志 / 隐私，不能打进完整包。
          if (kFullPackExcludedDirs.contains(low)) continue;
          if (!includeSaves && low == 'saves') continue;
          scan(e, depth + 1);
        } else if (e is File) {
          if (isExcludedFullPackFile(base)) continue;
          files.add(e);
        }
      }
    }

    scan(root, 0);
    if (files.isEmpty) {
      return const InstancePackResult(
        ok: false,
        message: '实例目录里没有可打包的文件',
      );
    }

    final total = files.length + (readmeText.trim().isEmpty ? 0 : 1);
    var done = 0;
    progressCb?.call(0, total, '正在压缩游戏文件');

    // ---- 2. 流式写入 ----
    final outFile = File(outputPath);
    outFile.parent.createSync(recursive: true);
    final encoder = ZipFileEncoder()..create(outputPath, level: 6);
    enc = encoder;
    for (final f in files) {
      final rel = f.path
          .substring(root.path.length)
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'^[/\\]+'), '');
      if (rel.isEmpty || !isSafeRelativeZipPath(rel)) continue;
      try {
        encoder.addFileSync(f, rel);
        done++;
      } catch (_) {
        // 单文件被占用 / 无权限：跳过，不中断整包。
      }
      if (done % 25 == 0) {
        progressCb?.call(done, total, '正在压缩 $rel');
        await Future<void>.delayed(Duration.zero);
      }
    }

    if (readmeText.trim().isNotEmpty) {
      readmeTmp = File('$outputPath.readme.tmp');
      readmeTmp.writeAsBytesSync(utf8.encode(readmeText));
      try {
        encoder.addFileSync(readmeTmp, 'README_解压说明.txt');
        done++;
      } catch (_) {}
    }

    progressCb?.call(total, total, '正在收尾');
    await enc.close();
    enc = null;

    final size = outFile.existsSync() ? outFile.lengthSync() : 0;
    return InstancePackResult(
      ok: true,
      message: '已导出 ${files.length} 个文件'
          '（${(size / 1024 / 1024).toStringAsFixed(1)} MB）',
      path: outputPath,
      fileCount: files.length,
      sizeBytes: size,
    );
  } catch (e) {
    return InstancePackResult(ok: false, message: '打包失败：$e');
  } finally {
    if (enc != null) {
      try {
        await enc.close();
      } catch (_) {}
    }
    if (readmeTmp != null) {
      try {
        if (readmeTmp.existsSync()) readmeTmp.deleteSync();
      } catch (_) {}
    }
  }
}
