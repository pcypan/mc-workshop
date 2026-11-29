/// 自包含整合包安装：把整合包所需的一切装进「安装目录下的同名子目录」。
///
/// 目标是一棵可独立启动的游戏根 `<installRoot>/<包名>/`：
///   `versions/<id>/<id>.json` + client.jar + libraries + assets + mods + overrides
///
/// 准备游戏根的资源获取顺序（用户约定）：
///   1. 整合包自带 —— 有些"懒人包"zip 直接带 versions/libraries/assets，优先用；
///   2. 完全相同版本复制 —— 本地已有 MC 版本 + 加载器版本都一致的实例，整棵复制；
///   3. 重新下载 —— 本地没有完全一致的（例如加载器小版本不同），避免串包。
///
/// 本模块只做编排与纯文件操作；下载/加载器安装复用 downloader.dart 的现成 API，
/// 整合包文件安装复用 mod_center.dart。所有步骤都可通过 [onStage] 汇报，便于
/// 现有三个入口（游戏中心安装页 / 资源获取页 / 整合包页）共用同一套 UI。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import '../core/modpack.dart' show safeModpackTarget;
import 'downloader.dart';
import 'download_manager.dart' show DownloadManager;
import 'instance.dart';
import 'mod_center.dart' show ModpackMissingFile, installModpack;
import 'net_engine.dart';

/// 游戏根的来源，写进日志/提示，便于用户理解这次是"复制"还是"下载"。
enum GameRootSource { bundled, copied, downloaded, reused }

/// 整合包解析出的依赖需求。
class PackRequirement {
  final String name;
  final String mcVersion;
  final String loader; // forge / neoforge / fabric / quilt / vanilla
  final String loaderVersion;
  final bool bundled; // zip 内是否自带可启动的 versions 树

  const PackRequirement({
    required this.name,
    required this.mcVersion,
    required this.loader,
    required this.loaderVersion,
    required this.bundled,
  });
}

/// 自包含安装结果。
class SelfContainedResult {
  final int fileCount;
  final String name;
  final String targetDir;
  final GameRootSource source;

  const SelfContainedResult({
    required this.fileCount,
    required this.name,
    required this.targetDir,
    required this.source,
  });
}

/// 阶段汇报：[stage] 是大阶段名，[done]/[total] 为该阶段内进度。
typedef StageReporter = void Function(
  String stage,
  int done,
  int total,
  String message,
);

String _baseName(String p) =>
    p.split(RegExp(r'[\\/]')).last.replaceAll(r'\', '');

/// 把包名转成安全文件夹名：去掉非法字符，空则用 modpack。
String safePackFolderName(String name) {
  final cleaned = name
      .replaceAll(RegExp(r'[<>:"|?*\\/]'), '_')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final result = cleaned.isEmpty ? 'modpack' : cleaned;
  // Windows 保留名与结尾的 dot/space 都会让目录创建失败。
  final reserved = RegExp(
    r'^(con|prn|aux|nul|com[1-9]|lpt[1-9])$',
    caseSensitive: false,
  );
  return reserved.hasMatch(result) ? '_$result' : result;
}

/// 读压缩包，解析整合包依赖需求。纯文件操作，不发网络请求。
///
/// 支持 Modrinth(.mrpack)、CurseForge(manifest.json)、MCBBS(mcbbs.packmeta)、
/// MultiMC/Prism(mmc-pack.json) 与 HMCL(modpack.json)；清单可在 zip 根目录
/// 或一级目录下（PCL 同款查法）。
/// [bundled] 判定：zip 内是否存在 `versions/*/<id>.json` —— 这类"懒人包"
/// 自带游戏本体，优先使用。
PackRequirement readPackRequirement(String archivePath) {
  final f = File(archivePath);
  if (!f.existsSync()) throw Exception('整合包文件不存在：$archivePath');
  final zip = ZipDecoder().decodeBytes(f.readAsBytesSync());
  final fallbackName = _baseName(archivePath);

  // 根目录和一级目录都查（PCL ModModpack.vb:27 同款），并按优先级选一种，
  // 避免 manifest.json 与 modrinth.index.json 共存时选错。
  const List<({String file, String kind})> manifestKinds = [
    (file: 'modrinth.index.json', kind: 'modrinth'),
    (file: 'manifest.json', kind: 'curseforge'),
    (file: 'mcbbs.packmeta', kind: 'mcbbs'),
    (file: 'mmc-pack.json', kind: 'mmc'),
    (file: 'modpack.json', kind: 'hmcl'),
  ];
  ArchiveFile? rec;
  String? kind;
  for (final entry in manifestKinds) {
    for (final e in zip.files) {
      final n = e.name.replaceAll('\\', '/').toLowerCase();
      final seg = n.split('/');
      if (seg.length > 2) continue;
      if (seg.last == entry.file) {
        rec = e;
        kind = entry.kind;
        break;
      }
    }
    if (rec != null) break;
  }
  if (rec == null || kind == null) {
    throw Exception(
      '未识别的整合包：需要 modrinth.index.json / manifest.json / '
      'mcbbs.packmeta / mmc-pack.json / modpack.json',
    );
  }

  final recBytes = rec.content;
  if (recBytes is! List<int>) throw Exception('整合包清单读取失败');
  final decoded = jsonDecode(utf8.decode(recBytes));
  if (decoded is! Map) throw Exception('整合包清单格式异常');

  var name = fallbackName;
  var mcVersion = '';
  var loader = '';
  var loaderVersion = '';

  String str(Map m, List<String> keys) {
    for (final k in keys) {
      final v = m[k];
      if (v != null && '$v'.trim().isNotEmpty) return '$v'.trim();
    }
    return '';
  }

  /// 从 `forge-47.2.0` / `fabric-loader 0.14.21` 这类文本里取加载器与版本。
  void loaderFrom(String text) {
    if (text.trim().isEmpty) return;
    final m = RegExp(r'(neoforge|forge|fabric|quilt)', caseSensitive: false)
        .firstMatch(text);
    if (m == null) return;
    loader = _normalizeLoader(m.group(1)!);
    final tail = text
        .substring(m.end)
        .replaceFirst(RegExp(r'^[\s_\-]*(loader)?[\s_\-]*'), '')
        .trim();
    if (tail.isNotEmpty) loaderVersion = tail;
  }

  switch (kind) {
    case 'curseforge': {
      final n = str(decoded, ['name']);
      if (n.isNotEmpty) name = n;
      final mc = decoded['minecraft'];
      mcVersion = mc is Map ? str(mc, ['version']) : '';
      if (mc is Map && mc['modLoaders'] is List) {
        for (final e in (mc['modLoaders'] as List).whereType<Map>()) {
          final id = str(e, ['id']);
          final i = id.indexOf('-');
          if (i > 0) {
            loader = id.substring(0, i).toLowerCase();
            loaderVersion = id.substring(i + 1);
            break;
          }
        }
      }
    }
    case 'modrinth': {
      final n = str(decoded, ['name']);
      if (n.isNotEmpty) name = n;
      final deps = decoded['dependencies'];
      final d = deps is Map ? deps : const <dynamic, dynamic>{};
      mcVersion = str(d, ['minecraft']);
      // Modrinth 官方 dependencies 键名是 fabric-loader / quilt-loader；
      // 同时兼容旧写法 fabric / quilt，统一归一化成 fabric / quilt。
      for (final key in [
        'neoforge',
        'forge',
        'fabric-loader',
        'fabric',
        'quilt-loader',
        'quilt',
      ]) {
        if (d.containsKey(key)) {
          loader = _normalizeLoader(key);
          loaderVersion = '${d[key] ?? ''}';
          break;
        }
      }
    }
    case 'mcbbs': {
      final manifest = decoded['manifest'] is Map
          ? decoded['manifest'] as Map
          : decoded;
      final n = str(manifest, ['name']);
      if (n.isNotEmpty) name = n;
      mcVersion = str(manifest, [
        'mcVersion',
        'minecraftVersion',
        'minecraft',
        'gameVersion',
      ]);
      final launch = decoded['launchInfo'] is Map
          ? decoded['launchInfo'] as Map
          : const <dynamic, dynamic>{};
      loaderFrom(str(launch, ['loader', 'loaderVersion']));
      if (loader.isEmpty) {
        loaderFrom(str(manifest, ['loader', 'loaderVersion']));
      }
    }
    case 'mmc': {
      final comps = decoded['components'] is List
          ? decoded['components'] as List
          : const <dynamic>[];
      for (final c in comps.whereType<Map>()) {
        final uid = str(c, ['uid']).toLowerCase();
        final v = str(c, ['version']);
        if (uid == 'net.minecraft') {
          mcVersion = v;
        } else if (uid.contains('neoforge') ||
            uid.contains('forge') ||
            uid.contains('fabric') ||
            uid.contains('quilt')) {
          // 必须传归一化名：net.fabricmc.fabric-loader 里的第一个 fabric
          // 出现在 fabricmc 中，直接整串匹配会把 "mc.fabric-loader" 当版本。
          final key = uid.contains('neoforge')
              ? 'neoforge'
              : uid.contains('forge')
                  ? 'forge'
                  : uid.contains('fabric')
                      ? 'fabric'
                      : 'quilt';
          loaderFrom('$key $v');
        }
      }
    }
    case 'hmcl': {
      final n = str(decoded, ['name']);
      if (n.isNotEmpty) name = n;
      mcVersion = str(decoded, ['minecraft', 'mcVersion', 'gameVersion']);
      final ver = decoded['version'] is Map
          ? decoded['version'] as Map
          : const <dynamic, dynamic>{};
      final id = str(ver, ['id']);
      if (mcVersion.isEmpty) {
        final vm = RegExp(r'\d+\.\d+(?:\.\d+)?').firstMatch(id);
        if (vm != null) mcVersion = vm.group(0)!;
      }
      loaderFrom('${str(decoded, ['loader', 'loaderVersion'])} $id');
    }
  }

  // 自带游戏根：zip 里有 versions/<id>/<id>.json（可能在 overrides/ 下）。
  var bundled = false;
  for (final e in zip.files) {
    final n = e.name.replaceAll('\\', '/').toLowerCase();
    if (!n.endsWith('.json')) continue;
    final seg = n.split('/');
    final vi = seg.indexOf('versions');
    if (vi < 0 || seg.length < vi + 3) continue;
    final id = seg[vi + 1];
    if (seg[vi + 2] == '$id.json') {
      bundled = true;
      break;
    }
  }

  return PackRequirement(
    name: _baseName(name),
    mcVersion: mcVersion,
    loader: loader,
    loaderVersion: loaderVersion,
    bundled: bundled,
  );
}

/// 在本地若干游戏根中找「MC 版本 + 加载器版本完全相同」的可启动实例。
/// 找不到返回 null —— 调用方据此决定是否重新下载。
InstanceInfo? findExactInstance(
  List<String> roots,
  PackRequirement req,
) {
  if (req.mcVersion.isEmpty) return null;
  for (final root in roots) {
    if (root.trim().isEmpty) continue;
    try {
      if (!Directory(root).existsSync()) continue;
      for (final inst in scanInstances(root)) {
        if (!inst.launchable) continue;
        if (inst.mcVersion != req.mcVersion) continue;
        final wantLoader = _normalizeLoader(req.loader);
        final gotLoader = _normalizeLoader(inst.loader);
        if (wantLoader != gotLoader) continue;
        if (wantLoader != 'vanilla' &&
            req.loaderVersion.isNotEmpty &&
            inst.loaderVersion != req.loaderVersion) {
          continue;
        }
        return inst;
      }
    } catch (_) {
      // 单个根不可读不影响其它候选。
    }
  }
  return null;
}

String _normalizeLoader(String loader) {
  final l = loader.trim().toLowerCase();
  if (l.isEmpty) return 'vanilla';
  if (l.contains('neo')) return 'neoforge';
  if (l.contains('forge')) return 'forge';
  if (l.contains('fabric')) return 'fabric';
  if (l.contains('quilt')) return 'quilt';
  return l;
}

/// 把整棵游戏根从 [src] 复制到 [dst]。只复制启动必需的目录：
/// `versions/<id>`、libraries、assets；保留已有文件不覆盖（src/dst 可能有交集）。
/// 返回复制的文件数。
int copyGameRoot(String src, String dst, String instanceId) {
  var copied = 0;
  final sep = Platform.pathSeparator;
  final jobs = <(String, String)>[
    ('$src$sep' 'versions$sep' '$instanceId', '$dst$sep' 'versions$sep' '$instanceId'),
    ('$src${sep}libraries', '$dst${sep}libraries'),
    ('$src${sep}assets', '$dst${sep}assets'),
  ];
  for (final (s, d) in jobs) {
    final sd = Directory(s);
    if (!sd.existsSync()) continue;
    for (final entity in sd.listSync(recursive: true)) {
      if (entity is! File) continue;
      final rel = entity.path.substring(s.length);
      final out = '$d$rel';
      final of = File(out);
      if (of.existsSync() && of.lengthSync() == entity.lengthSync()) continue;
      of.parent.createSync(recursive: true);
      of.writeAsBytesSync(entity.readAsBytesSync());
      copied++;
    }
  }
  return copied;
}

/// 把 zip 内自带的游戏根文件（versions/libraries/assets，含 overrides/ 前缀）
/// 解压到 [dst]。仅解启动必需的三个目录，避免把 server 配置带进客户端。
/// 返回写入文件数。
int extractBundledGameRoot(String archivePath, String dst) {
  final zip = ZipDecoder().decodeBytes(File(archivePath).readAsBytesSync());
  var written = 0;
  for (final f in zip.files) {
    final n = f.name.replaceAll('\\', '/');
    if (n.endsWith('/')) continue;
    var rel = n;
    final low = n.toLowerCase();
    if (low.startsWith('overrides/')) {
      rel = n.substring('overrides/'.length);
    } else if (low.startsWith('client-overrides/')) {
      rel = n.substring('client-overrides/'.length);
    } else if (low.startsWith('server-overrides/') ||
        low.startsWith('mods/') ||
        low.startsWith('config/')) {
      // mods/config 由 installModpack 统一处理，这里只关心游戏本体。
      continue;
    }
    final lowRel = rel.toLowerCase();
    final useful = lowRel.startsWith('versions/') ||
        lowRel.startsWith('libraries/') ||
        lowRel.startsWith('assets/');
    if (!useful) continue;
    final out = safeModpackTarget(dst, rel);
    if (out == null) throw Exception('整合包含非法文件路径：$rel');
    final bytes = f.content;
    if (bytes is! List<int>) continue;
    final of = File(out);
    if (of.existsSync() && of.lengthSync() == bytes.length) {
      continue;
    }
    of.parent.createSync(recursive: true);
    of.writeAsBytesSync(bytes);
    written++;
  }
  return written;
}

/// 一站式自包含安装。
///
/// [installRoot] 是玩家选的整合包安装目录；实际目标是 `<installRoot>/<包名>/`。
/// [searchRoots] 是可复制/校验的本地游戏根（游戏中心的 .minecraft 等）。
/// [javaPath] 仅在安装 Forge/NeoForge 加载器时需要。
Future<SelfContainedResult> installSelfContainedModpack(
  String archivePath,
  String installRoot, {
  required List<String> searchRoots,
  String javaPath = '',
  DownloadSource source = const DownloadSource(),
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  StageReporter? onStage,
}) async {
  final req = readPackRequirement(archivePath);
  final sep = Platform.pathSeparator;
  final target = safeModpackTarget(
    installRoot,
    safePackFolderName(req.name),
  );
  if (target == null) throw Exception('整合包名不能作为目录：${req.name}');
  Directory(target).createSync(recursive: true);

  void report(String stage, int done, int total, String msg) {
    onStage?.call(stage, done, total, msg);
    onProgress?.call(NetProgress(stage, done, total, msg));
  }

  var gameSource = GameRootSource.downloaded; // 默认值，各分支会覆盖
  var ready = false;

  // ① 整合包自带游戏根 —— 优先解压使用。
  if (req.bundled) {
    report('游戏本体', 0, 1, '整合包自带游戏版本，正在解压');
    extractBundledGameRoot(archivePath, target);
    ready = scanInstances(target).any((e) => e.launchable);
    if (ready) gameSource = GameRootSource.bundled;
  }

  // ② 本地已有完全相同的版本 + 加载器 —— 整棵复制（快、省流量、不串包）。
  if (!ready) {
    final exact = findExactInstance(searchRoots, req);
    if (exact != null) {
      report('游戏本体', 0, 1, '复制已安装的版本 ${exact.id}');
      copyGameRoot(
        exact.dir.substring(0, exact.dir.lastIndexOf('$sep' 'versions$sep')),
        target,
        exact.id,
      );
      ready = scanInstances(target).any((e) => e.launchable) ||
          scanInstances(target).isNotEmpty;
      if (ready) gameSource = GameRootSource.copied;
    }
  }

  // ③ 上面的实例已经就位（例如目标目录本身就是游戏根）——直接复用。
  if (!ready) {
    final existing = scanInstances(target);
    if (existing.isNotEmpty) {
      ready = true;
      gameSource = GameRootSource.reused;
    }
  }

  // ④ 都没有：按依赖重新下载原版 + 对应加载器。
  if (!ready) {
    if (req.mcVersion.isEmpty) {
      throw Exception('整合包未声明 Minecraft 版本，无法自动准备游戏环境');
    }
    report('游戏本体', 0, 1, '下载原版 ${req.mcVersion}');
    final versions = await fetchVersionManifest(source, cancel: cancel);
    final rv = versions.firstWhere(
          (v) => v.id == req.mcVersion,
          orElse: () => throw Exception('版本清单里没有 ${req.mcVersion}'),
        );
    await installVanilla(
      target,
      rv,
      source,
      onProgress: (p) => report(p.stage, p.done, p.total, p.message),
      cancel: cancel,
    );
    final loader = _normalizeLoader(req.loader);
    if (loader == 'forge' || loader == 'neoforge') {
      report('加载器', 0, 1, '安装 ${loader.toUpperCase()} ${req.loaderVersion}');
      await installForgeLike(
        target,
        mcVersion: req.mcVersion,
        loaderVersion: req.loaderVersion,
        javaPath: javaPath,
        neoForge: loader == 'neoforge',
        source: source,
        onProgress: (p) => report(p.stage, p.done, p.total, p.message),
        cancel: cancel,
      );
    } else if (loader == 'fabric' || loader == 'quilt') {
      report('加载器', 0, 1, '安装 ${loader.toUpperCase()}');
      await installFabricLike(
        target,
        mcVersion: req.mcVersion,
        quilt: loader == 'quilt',
        loaderVersion: req.loaderVersion,
        source: source,
        onProgress: (p) => report(p.stage, p.done, p.total, p.message),
        cancel: cancel,
      );
    }
    gameSource = GameRootSource.downloaded;
  }

  report('整合包文件', 0, 1, '安装 mods 与 overrides');
  final (int count, String name) = await installModpack(
    archivePath,
    target,
    manager: DownloadManager.instance,
    versionRoots: [target, ...searchRoots],
    onProgress: onProgress,
    cancel: cancel,
    onFailures: onFailures,
    onMissing: onMissing,
  );
  report('完成', 1, 1, '已安装 $name → ${_baseName(target)}');
  return SelfContainedResult(
    fileCount: count,
    name: name,
    targetDir: target,
    source: gameSource,
  );
}
