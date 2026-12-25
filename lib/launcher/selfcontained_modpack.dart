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
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';

import '../core/async_env.dart';
import '../core/modpack.dart'
    show
        decodeZipTolerant,
        manifestIsMcbbs,
        mcbbsLoader,
        mcbbsMcVersion,
        modpackWorkDir,
        parseFullPackVersionText,
        resolvePackManifest,
        safeModpackTarget;
import '../core/modpack.dart' show ModpackKind;
import '../core/modpack_resources.dart' show CfLinkCache, extractLoaderVersion;
import '../core/retry_unpack.dart' show retryUnpack;
import '../core/workshop_apply.dart' show pruneMissingResourcePacks;
import 'downloader.dart';
import 'download_coordinator.dart' show DownloadCoordinator;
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

  /// PCL/HMCL 完整包：无 modrinth/manifest 清单，版本信息在
  /// `.minecraft/versions/*/*.json` 里，客户端文件也在 `.minecraft/` 下。
  final bool fullPack;

  const PackRequirement({
    required this.name,
    required this.mcVersion,
    required this.loader,
    required this.loaderVersion,
    required this.bundled,
    this.fullPack = false,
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

/// 把内层子阶段（版本描述 / 客户端 / 依赖库 / 资源文件…）折算成外层阶段
/// 的一条进度。
///
/// 以前外层「游戏本体」只在开始时报一次 0/1，真正进度全在内层条目上，
/// 于是外层永远 0%、静止计时一路涨，看起来像卡死。这里按已出现的子阶段
/// 取平均，外层进度条跟着动，内层明细仍然照常显示。
class StageAggregator {
  StageAggregator(this._emit, this.outer, {this.label = ''});

  final void Function(String stage, int done, int total, String msg) _emit;
  final String outer;
  final String label;
  final Map<String, double> _ratios = {};

  /// 喂一个子阶段进度。[inner] 相同则覆盖，不同则增加分母。
  void feed(String inner, int done, int total, String msg) {
    _ratios[inner] = total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
    final avg = _ratios.isEmpty
        ? 0.0
        : _ratios.values.fold(0.0, (a, b) => a + b) / _ratios.length;
    _emit(
      outer,
      (avg * 100).round().clamp(0, 100),
      100,
      label.isEmpty ? msg : '$label：$msg',
    );
  }

  void complete(String msg) => _emit(outer, 100, 100, msg);
}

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

/// 安装根选错时抛的异常：`toString()` 直接是中文提示，UI 不必再剥
/// `Exception: ` 前缀。
class InstallRootException implements Exception {
  final String message;
  const InstallRootException(this.message);

  @override
  String toString() => message;
}

/// 检查玩家给的「整合包安装根」是否选错层级。
///
/// 安装目标是 `<installRoot>/<包名>/`，所以 [installRoot] 必须是**放包的父目录**
/// （`<.minecraft>/versions`、某个磁盘目录都行）。两种常见的选错：
/// - 选成了某个版本目录 `versions/<id>`（同目录有同名 json）→ 会装出
///   `versions/<id>/<包名>` 这种三层残骸，PCL 和本程序都认不出来；
/// - 选成了某个整合包包根（内部还有一层 `versions/<id>/<id>.json`）→ 包中套包。
///
/// 返回中文提示；没问题返回 null。
String? installRootProblem(String installRoot) {
  final root = installRoot.trim();
  if (root.isEmpty) return '整合包安装目录不能为空';
  final sep = Platform.pathSeparator;
  final parts = root
      .replaceAll('\\', '/')
      .split('/')
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return null;
  final name = parts.last;
  // 版本目录：同名 json 就在旁边。
  if (File('$root$sep$name.json').existsSync()) {
    return '「$root」本身是一个游戏版本目录，整合包会装进它里面，'
        '变成 versions/<版本>/<包名> 的三层结构。请把安装目录改成它的上一级。';
  }
  // 整合包包根：内部再嵌一层 versions/<id>/<id>.json。
  try {
    final nested = Directory('$root$sep''versions');
    if (nested.existsSync()) {
      for (final e in nested.listSync()) {
        if (e is! Directory) continue;
        final id = e.path.split(sep).last;
        if (File('${e.path}$sep$id.json').existsSync()) {
          return '「$root」已经是某个整合包的根目录，不能在里面再装一个包。'
              '请把安装目录改成它的上一级。';
        }
      }
    }
  } catch (_) {
    // 读不到就交给后续流程，别因探测失败挡住安装。
  }
  return null;
}

/// [ModpackKind] → 本文件 switch 使用的内部类型键。
String _packKindKey(ModpackKind kind) => switch (kind) {
      ModpackKind.mrpack => 'modrinth',
      ModpackKind.mcbbs => 'mcbbs',
      ModpackKind.mmc => 'mmc',
      ModpackKind.hmcl => 'hmcl',
      _ => 'curseforge',
    };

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
  // 完整包可达 1~2 GB，不能 readAsBytesSync 整包进内存；只流式读中央目录。
  final input = InputFileStream(archivePath);
  late Archive zip;
  try {
    zip = decodeZipTolerant(input);
  } finally {
    input.close();
  }
  final fallbackName = _baseName(archivePath);
  var name = fallbackName;
  var mcVersion = '';
  var loader = '';
  var loaderVersion = '';
  var fullPack = false;

  // 清单定位与识别层共用 core/modpack.dart 的 resolvePackManifest：
  // 同一张表、同一优先级（mcbbs / mmc 在 manifest.json 之前，双清单包不会
  // 被当成 CurseForge），且子目录里的 overrides/manifest.json 不算清单。
  final hit = resolvePackManifest(zip.files.map((e) => e.name));
  ArchiveFile? rec;
  String? kind;
  if (hit != null) {
    for (final e in zip.files) {
      if (e.name == hit.entryName) {
        rec = e;
        break;
      }
    }
    if (rec != null) kind = _packKindKey(hit.kind);
  }
  if (rec == null || kind == null) {
    // PCL/HMCL 完整包没有清单：从 .minecraft/versions 的版本 json 里
    // 解析 MC 与加载器版本（这类 json 常没有 inheritsFrom）。
    // 只认严格的 `versions/<id>/<id>.json`：实测懒人包里还有
    // `versions/<id>/config/*.json` 这类 mod 配置，内容可能恰好含 `1.20.1`，
    // 旧逻辑会把它们先当成版本 JSON，解析出空 loader，进而误走下载分支。
    final versionJsons = <ArchiveFile>[];
    for (final e in zip.files) {
      final n = e.name.replaceAll('\\', '/').toLowerCase();
      final seg = n.split('/');
      final vi = seg.indexOf('versions');
      if (vi < 0 || seg.length != vi + 3) continue;
      if (!seg.last.endsWith('.json') || seg.last != '${seg[vi + 1]}.json') {
        continue;
      }
      versionJsons.add(e);
    }
    // 多个版本共存时：取第一个有效 MC 版本 + 第一个能识别的加载器，
    // 避免先命中原版 json 而漏掉带 forge 的版本。
    for (final e in versionJsons) {
      try {
        final meta =
            parseFullPackVersionText(utf8.decode(e.content, allowMalformed: true));
        if (meta == null) continue;
        if (mcVersion.isEmpty) mcVersion = meta.mcVersion;
        // 关键：版本目录里常同时有原版 json 和加载器 json（如 1.21.1 与
        // 1.21.1-NeoForge_21.1.119）。原版 json 解析出空加载器，不能立刻
        // 归一化成 vanilla 占位，否则后面的 NeoForge/Forge json 再也填不进来。
        if (loader.isEmpty && meta.loader.trim().isNotEmpty) {
          loader = _normalizeLoader(meta.loader);
          loaderVersion = extractLoaderVersion(meta.loader);
        }
        fullPack = true;
      } catch (_) {}
    }
    if (fullPack) {
      if (loader.isEmpty) loader = 'vanilla';
      name = _baseName(archivePath).replaceFirst(RegExp(r'\.[^.]+$'), '');
    }
    if (!fullPack) {
      throw Exception(
        '未识别的整合包：需要 modrinth.index.json / manifest.json / '
        'mcbbs.packmeta / mmc-pack.json / modpack.json 或完整包版本 json',
      );
    }
  }

  if (fullPack) {
    return PackRequirement(
      name: name,
      mcVersion: mcVersion,
      loader: loader,
      loaderVersion: loaderVersion,
      bundled: true,
      fullPack: true,
    );
  }

  final recBytes = rec!.content;
  final decoded = jsonDecode(utf8.decode(recBytes));
  if (decoded is! Map) throw Exception('整合包清单格式异常');
  // manifest.json 带 addons 字段的是 MCBBS 包（PCL 同款），改判后走
  // MCBBS 的 addons/launchInfo 解析，避免取错 CF 的 minecraft.version。
  if (kind == 'curseforge' && manifestIsMcbbs(decoded)) {
    kind = 'mcbbs';
  }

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
      // 新版 mcbbs.packmeta（manifestVersion 2）把 MC 版本与加载器写在
      // addons 数组里，旧字段读不到。统一交给 mcbbsMcVersion / mcbbsLoader，
      // 兼顾旧字段与 addons 两种结构。
      mcVersion = mcbbsMcVersion(decoded);
      final fromAddons = mcbbsLoader(decoded);
      if (fromAddons.$1.isNotEmpty) {
        loader = fromAddons.$1;
        loaderVersion = fromAddons.$2;
      }
      final launch = decoded['launchInfo'] is Map
          ? decoded['launchInfo'] as Map
          : const <dynamic, dynamic>{};
      if (loader.isEmpty) {
        loaderFrom(str(launch, ['loader', 'loaderVersion']));
      }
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
    fullPack: fullPack,
  );
}

/// 在后台 isolate 读包需求：1~2 GB 完整包的中央目录解析耗时较长，
/// 同步执行会卡住安装页主线程。Isolate.run 只接受单个参数，用 Record 打包。
Future<PackRequirement> readPackRequirementInIsolate(
  String archivePath,
) =>
    Isolate.run(() => readPackRequirement(archivePath));

/// 在后台 isolate 解压整合包自带的游戏根，避免同步解压 1~2 GB 卡死 UI。
Future<int> extractBundledGameRootInIsolate(
  String archivePath,
  String dst,
) =>
    Isolate.run(() => extractBundledGameRoot(archivePath, dst));

/// 在后台 isolate 解压完整包的 mods/config/资源包等客户端文件。
Future<int> installFullPackClientFilesInIsolate(
  String archivePath,
  String dst,
) =>
    Isolate.run(() => installFullPackClientFiles(archivePath, dst));

/// 在后台 isolate 复制「MC 版本 + 加载器完全相同」的整个实例。
///
/// `versions/` + `libraries/` + `assets/` 动辄 3600+ 个文件、400~600 MB，
/// 同步 readAsBytesSync + writeAsBytesSync 会把主线程占满好几分钟
/// （实测「必要依赖」阶段 8 分钟无日志、界面完全无响应）。
Future<int> copyGameRootInIsolate(
  String src,
  String dst,
  String instanceId,
) =>
    Isolate.run(() => copyGameRoot(src, dst, instanceId));

/// 在后台 isolate 复制原版共享资源（libraries / assets / `versions/<mc>`）。
///
/// 同 [copyGameRootInIsolate]：几千个文件同步复制必须离开 UI 线程，
/// 否则「整合包安装」与「一键汉化」在复用本地版本时都会假死。
Future<int> copySharedVanillaRootInIsolate(
  String src,
  String dst,
  String mcVersion,
) =>
    Isolate.run(() => copySharedVanillaRoot(src, dst, mcVersion));

/// 带 PCL 同款 5 次重试的游戏根解压：文件被占用时递增等待后重试。
/// 写出的文件数 > 0 视为成功（空包也允许，由调用方后续校验 launchable）。
Future<int> extractBundledGameRootWithRetry(
  String archivePath,
  String dst, {
  void Function(int attempt, Object? error)? onRetry,
}) =>
    retryUnpack<int>(
      action: (a) => extractBundledGameRootInIsolate(archivePath, dst),
      succeeded: (n) => n >= 0,
      onRetry: onRetry,
    );

/// 完整包版本 json 的 `assets` 字段留空时，用包内 `assets/indexes` 的实际
/// 索引文件把字段补上，返回补写的版本数。
///
/// PCL/HMCL 完整包常把 `"assets"` 留空（甚至没有该字段），但 `assets/indexes`
/// 里其实有 `5.json` / `17.json` / `1.12.json`。不补的话实例体检会判
/// `hasAssetIndex=false`，安装流程误以为自带环境不完整，又走联网下载原版分支，
/// 启动时也会按 id 猜错索引（如把 1.20.1 猜成 `1.20`）。
int normalizeBundledAssetIndexes(String root) {
  final sep = Platform.pathSeparator;
  final versionsDir = Directory('$root${sep}versions');
  if (!versionsDir.existsSync()) return 0;
  final indexesDir = Directory('$root${sep}assets${sep}indexes');
  final indexIds = <String>{};
  if (indexesDir.existsSync()) {
    try {
      for (final e in indexesDir.listSync()) {
        if (e is! File) continue;
        final name = e.path.split(sep).last;
        if (!name.toLowerCase().endsWith('.json')) continue;
        indexIds.add(name.substring(0, name.length - 5));
      }
    } catch (_) {}
  }
  if (indexIds.isEmpty) return 0;

  var fixed = 0;
  List<FileSystemEntity> entries;
  try {
    entries = versionsDir.listSync();
  } catch (_) {
    return 0;
  }
  for (final entry in entries) {
    if (entry is! Directory) continue;
    final id = entry.path.split(sep).last;
    final jsonFile = File('${entry.path}$sep$id.json');
    if (!jsonFile.existsSync()) continue;
    Map<String, dynamic> json;
    try {
      final raw = jsonDecode(jsonFile.readAsStringSync());
      if (raw is! Map) continue;
      json = Map<String, dynamic>.from(raw);
    } catch (_) {
      continue;
    }
    final current = '${json['assets'] ?? ''}'.trim();
    if (current.isNotEmpty && indexIds.contains(current)) continue;

    var pick = '';
    // 1) 版本 json 自带 assetIndex.id 时优先用它。
    final ai = json['assetIndex'];
    if (ai is Map) {
      final aid = '${ai['id'] ?? ''}'.trim();
      if (aid.isNotEmpty && indexIds.contains(aid)) pick = aid;
    }
    // 2) 子版本（如 Forge）可继承父版本（原版 json）的 assets。
    if (pick.isEmpty) {
      final inh = '${json['inheritsFrom'] ?? ''}'.trim();
      if (inh.isNotEmpty && inh != id) {
        try {
          final parentFile = File('$root${sep}versions$sep$inh$sep$inh.json');
          if (parentFile.existsSync()) {
            final parent = jsonDecode(parentFile.readAsStringSync());
            if (parent is Map) {
              var pa = '${parent['assets'] ?? ''}'.trim();
              if (pa.isEmpty && parent['assetIndex'] is Map) {
                pa = '${(parent['assetIndex'] as Map)['id'] ?? ''}'.trim();
              }
              if (pa.isNotEmpty && indexIds.contains(pa)) pick = pa;
            }
          }
        } catch (_) {}
      }
    }
    // 3) 包内只有一个索引文件时，直接用它。
    if (pick.isEmpty && indexIds.length == 1) pick = indexIds.first;
    if (pick.isEmpty) continue;

    json['assets'] = pick;
    try {
      jsonFile.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(json));
      fixed++;
    } catch (_) {
      // 单文件被占用 / 无权限：跳过，后续流程仍会走兜底。
    }
  }
  return fixed;
}

/// 带 PCL 同款 5 次重试的完整包客户端文件解压。
Future<int> installFullPackClientFilesWithRetry(
  String archivePath,
  String dst, {
  void Function(int attempt, Object? error)? onRetry,
}) =>
    retryUnpack<int>(
      action: (a) => installFullPackClientFilesInIsolate(archivePath, dst),
      succeeded: (n) => n >= 0,
      onRetry: onRetry,
    );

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
            !sameLoaderVersion(inst.loaderVersion, req.loaderVersion)) {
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

/// 在本地若干游戏根中找「MC 版本相同、加载器可以不同」的可启动实例。
///
/// 与 [findExactInstance] 的区别：不要求加载器一致。libraries 与 assets 与
/// 加载器版本无关，同 MC 版本的资源可以直接复用，只是加载器要另装。
InstanceInfo? findSameMcInstance(List<String> roots, String mcVersion) {
  if (mcVersion.trim().isEmpty) return null;
  for (final root in roots) {
    if (root.trim().isEmpty) continue;
    try {
      if (!Directory(root).existsSync()) continue;
      for (final inst in scanInstances(root)) {
        if (!inst.launchable) continue;
        if (inst.mcVersion != mcVersion) continue;
        return inst;
      }
    } catch (_) {
      // 单个根不可读不影响其它候选。
    }
  }
  return null;
}

/// 找一个「带原版共享资源、且存在同 MC 版本痕迹」的游戏根，用于复制
/// `libraries/` 与 `assets/`。
///
/// 与 [findSameMcInstance] 的区别是不要求该实例可启动：PCL / HMCL 的
/// 完整包经常把资源索引塞进版本 json 的 libraries 里、`assets` 字段留空，
/// 实例体检会判成不可启动，但它的 483 个库和 7878 个资源对象仍然能直接
/// 搬过来，省掉 400–600 MB 重下。
String? findSharedVanillaRoot(List<String> roots, String mcVersion) {
  if (mcVersion.trim().isEmpty) return null;
  final sep = Platform.pathSeparator;
  bool hasVanillaDirs(String dir) =>
      dir.trim().isNotEmpty &&
      (Directory('$dir${sep}assets').existsSync() ||
          Directory('$dir${sep}libraries').existsSync());

  for (final root in roots) {
    if (root.trim().isEmpty) continue;
    try {
      if (!Directory(root).existsSync()) continue;
      for (final inst in scanInstances(root)) {
        if (inst.mcVersion != mcVersion) continue;
        // 普通实例的资源在游戏根（inst.root == root）；自包含整合包
        // （`versions/<包名>/assets`、`libraries`）的游戏根是包根，
        // 也有少数 PCL 包把资源直接放在版本目录下。
        for (final cand in [inst.root, inst.dir, root]) {
          if (hasVanillaDirs(cand)) return cand;
        }
      }
    } catch (_) {
      // 单个根不可读不影响其它候选。
    }
  }
  return null;
}

/// 实例 [inst] 所属游戏根：普通 `.../.minecraft/versions/<id>` → `.../.minecraft`，
/// 自包含包 `.../versions/<包名>/versions/<id>` → `.../versions/<包名>`。
String? gameRootOfInstance(InstanceInfo inst) {
  final i = inst.dir.lastIndexOf(
      '${Platform.pathSeparator}versions${Platform.pathSeparator}');
  if (i <= 0) return null;
  return inst.dir.substring(0, i);
}

/// 在 [searchRoots] 里找可复用的本地原版资源来源（游戏根 + 可读标签）。
///
/// 统一「安装」与「一键汉化补下」两条链路的复用口径：
/// ① 优先找同 MC 版本且可启动的实例（加载器版本可以不同）；
/// ② 找不到可启动实例时用 [findSharedVanillaRoot] 兜底，覆盖资源索引缺失
///    而体检不可启动、但 assets/libraries 仍完整的自包含整合包。
({String root, String label})? findReusableVanillaSource(
  List<String> searchRoots,
  String mcVersion,
) {
  final sameMc = findSameMcInstance(searchRoots, mcVersion);
  if (sameMc != null) {
    final root = gameRootOfInstance(sameMc);
    if (root != null) return (root: root, label: sameMc.id);
  }
  final shared = findSharedVanillaRoot(searchRoots, mcVersion);
  if (shared != null) return (root: shared, label: _baseName(shared));
  return null;
}

/// 只复制「与加载器无关」的原版共享资源：`libraries/`、`assets/` 与
/// `versions/<mcVersion>/`（client.jar + 版本 json）。
///
/// 场景：本地已有同 MC 版本、但加载器小版本不同的实例。整棵复制会带进一个
/// 加载器不匹配的版本目录，所以这里只搬共享部分；之后 [installVanilla] 见到
/// 已存在的库与资源会直接跳过，不必把 3600 个原版资源再下一遍。
/// 返回复制的文件数；源目录不可读时返回 0，调用方继续走完整下载。
int copySharedVanillaRoot(String src, String dst, String mcVersion) {
  final sep = Platform.pathSeparator;
  var copied = 0;
  final jobs = <(String, String)>[
    ('$src${sep}libraries', '$dst${sep}libraries'),
    ('$src${sep}assets', '$dst${sep}assets'),
    if (mcVersion.trim().isNotEmpty)
      ('$src${sep}versions$sep$mcVersion', '$dst${sep}versions$sep$mcVersion'),
  ];
  for (final (s, d) in jobs) {
    final sd = Directory(s);
    if (!sd.existsSync()) continue;
    List<FileSystemEntity> entities;
    try {
      entities = sd.listSync(recursive: true);
    } catch (_) {
      continue;
    }
    for (final entity in entities) {
      if (entity is! File) continue;
      final rel = entity.path.substring(s.length);
      final of = File('$d$rel');
      try {
        // 同长度视为同一文件：maven 坐标里的文件不会同名不同内容。
        if (of.existsSync() && of.lengthSync() == entity.lengthSync()) continue;
        of.parent.createSync(recursive: true);
        of.writeAsBytesSync(entity.readAsBytesSync());
        copied++;
      } catch (_) {
        // 单文件被占用 / 无权限：跳过，后续 installVanilla 会补下。
      }
    }
  }
  return copied;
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

/// 目标目录里是否已有「MC 版本 + 加载器 + 加载器版本」都与清单一致的实例。
///
/// 整合包安装的复用判定必须走这一条：只看「有实例」会让上一次失败留下的
/// 原版 1.20.1 冒充「环境已就绪」，于是清单要求的 Forge 被静默跳过，
/// 玩家点启动才看到「缺加载器」，再被一键补装成另一个版本。
bool hasManifestLoader(String root, PackRequirement req) {
  final want = _normalizeLoader(req.loader);
  final wantVer = req.loaderVersion.trim();
  for (final e in scanInstances(root)) {
    if (!e.launchable) continue;
    if (req.mcVersion.isNotEmpty && e.mcVersion != req.mcVersion) continue;
    if (_normalizeLoader(e.loader) != want) continue;
    if (want != 'vanilla' && wantVer.isNotEmpty) {
      // Forge/NeoForge 的库坐标是 `net.minecraftforge:forge:1.20.1-47.4.0`，
      // 解析出的 loaderVersion 带 MC 前缀（1.20.1-47.4.0），清单里只写
      // 47.4.0；要按后缀比对，否则永远判「不一致」，每次安装都重装加载器。
      if (!sameLoaderVersion(e.loaderVersion, wantVer)) continue;
    }
    return true;
  }
  return false;
}

/// 加载器版本是否同一版：`1.20.1-47.4.0` 与 `47.4.0` 视为相同，
/// `47.4.28` 与 `47.4.0` 不同。
bool sameLoaderVersion(String have, String want) {
  final h = have.trim().toLowerCase();
  final w = want.trim().toLowerCase();
  if (h.isEmpty) return false;
  if (h == w) return true;
  return h.endsWith('-$w') || h.startsWith('$w-') || h.contains('-$w-');
}

/// 读包根 json 的现有键值（宽松解析，损坏/不存在都当空），用于 merge 写，
/// 避免重装时把 savesImportedFrom 等扩展字段冲掉。
Map<String, dynamic> _readPackMeta(File file) {
  final m = <String, dynamic>{};
  if (!file.existsSync()) return m;
  try {
    final old = jsonDecode(file.readAsStringSync());
    if (old is Map) m.addAll(old.map((k, v) => MapEntry('$k', v)));
  } catch (_) {}
  return m;
}

void _writePackMeta(File file, Map<String, dynamic> meta) {
  file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(meta));
}

/// 把整合包清单里的加载器要求写到包根，供启动时的「补装加载器」按清单
/// 装对的版本，而不是去取该 MC 版本的最新 Forge。
///
/// merge 写：只覆盖本函数负责的 4 个字段，保留 savesImportedFrom 等其它键。
String? writePackRequirement(String root, PackRequirement req) {
  if (req.mcVersion.isEmpty) return null;
  final file = File('$root${Platform.pathSeparator}$kPackRequirementFile');
  try {
    final meta = _readPackMeta(file);
    meta['name'] = req.name;
    meta['mcVersion'] = req.mcVersion;
    meta['loader'] = _normalizeLoader(req.loader);
    meta['loaderVersion'] = req.loaderVersion;
    _writePackMeta(file, meta);
    return file.path;
  } catch (_) {
    return null;
  }
}

/// 在包根清单里记下存档来源（安装后自动/手动搬入时调用）。
///
/// 供以后判断「这份存档从哪搬来」，避免重装重复复制。merge 写，
/// 不覆盖 name / mcVersion / loader 等既有字段。
String? markSavesImportedFrom(String root, String sourceGameRoot) {
  final src = sourceGameRoot.trim();
  if (src.isEmpty) return null;
  final file = File('$root${Platform.pathSeparator}$kPackRequirementFile');
  try {
    final meta = _readPackMeta(file);
    meta['savesImportedFrom'] = src;
    _writePackMeta(file, meta);
    return file.path;
  } catch (_) {
    return null;
  }
}

/// 读包根清单里记下的存档来源；没有 / 损坏返回 null。
String? readSavesImportedFrom(String root) {
  final file = File('$root${Platform.pathSeparator}$kPackRequirementFile');
  if (!file.existsSync()) return null;
  try {
    final m = jsonDecode(file.readAsStringSync()) as Map;
    final s = '${m['savesImportedFrom'] ?? ''}'.trim();
    return s.isEmpty ? null : s;
  } catch (_) {
    return null;
  }
}

/// 包根清单快照文件名（不是给游戏读的，仅本启动器复用）。
const String kPackRequirementFile = '.mcworkshop-pack.json';

/// 读包根清单快照；没有就返回 null（老安装或手工复制的包根）。
PackRequirement? readPackRequirementFile(String root) {
  final file = File('$root${Platform.pathSeparator}$kPackRequirementFile');
  if (!file.existsSync()) return null;
  try {
    final m = jsonDecode(file.readAsStringSync()) as Map;
    final mc = '${m['mcVersion'] ?? ''}'.trim();
    if (mc.isEmpty) return null;
    return PackRequirement(
      name: '${m['name'] ?? ''}',
      mcVersion: mc,
      loader: '${m['loader'] ?? 'vanilla'}',
      loaderVersion: '${m['loaderVersion'] ?? ''}',
      bundled: false,
    );
  } catch (_) {
    return null;
  }
}

/// 把整棵游戏根从 [src] 复制到 [dst]。只复制启动必需的目录：
/// `versions/<id>`、libraries、assets；保留已有文件不覆盖（src/dst 可能有交集）。
/// 返回复制的文件数。
int copyGameRoot(String src, String dst, String instanceId) {
  var copied = 0;
  final sep = Platform.pathSeparator;
  // 继承型版本（Forge / NeoForge / Fabric）的客户端 jar、资源索引都放在
  // `inheritsFrom` 指向的父版本目录里，只搬加载器目录会装出一个缺原版
  // client.jar 的「半残实例」，随后又被判不就绪而重新下载。
  final versionIds = <String>[instanceId];
  var current = instanceId;
  for (var depth = 0; depth < 8; depth++) {
    final jf = File('$src${sep}versions$sep$current$sep$current.json');
    if (!jf.existsSync()) break;
    String parent = '';
    try {
      final j = jsonDecode(jf.readAsStringSync());
      if (j is Map) parent = '${j['inheritsFrom'] ?? ''}'.trim();
    } catch (_) {}
    if (parent.isEmpty || versionIds.contains(parent)) break;
    versionIds.add(parent);
    current = parent;
  }
  final jobs = <(String, String)>[
    for (final id in versionIds)
      ('$src$sep' 'versions$sep' '$id', '$dst$sep' 'versions$sep' '$id'),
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

/// 把 zip 内自带的游戏根文件（versions/libraries/assets）解压到 [dst]。
///
/// 兼容三种前缀：
///   - `versions/...`（常规懒人包）
///   - `overrides/versions/...`
///   - `懒人包/.minecraft/versions/...`（PCL/HMCL 完整包）
/// 只解启动必需的三个目录；mods/config 等由 [installFullPackClientFiles]
/// 或 [installModpack] 处理。全程流式解码，避免整包读进内存。
int extractBundledGameRoot(String archivePath, String dst) {
  final input = InputFileStream(archivePath);
  try {
    final zip = decodeZipTolerant(input);
    var written = 0;
    for (final f in zip.files) {
      final n = f.name.replaceAll('\\', '/');
      if (n.endsWith('/')) continue;
      final low = n.toLowerCase();
      if (low.startsWith('server-overrides/') ||
          low.contains('/server-overrides/')) {
        continue;
      }
      var rel = n;
      if (low.startsWith('overrides/')) {
        rel = n.substring('overrides/'.length);
      } else if (low.startsWith('client-overrides/')) {
        rel = n.substring('client-overrides/'.length);
      }
      final parts = rel.split('/');
      // 找到 versions / libraries / assets 段，丢掉它前面的所有前缀
      // （顶层目录名、.minecraft、overrides 等）。
      var idx = -1;
      for (var i = 0; i < parts.length - 1; i++) {
        final p = parts[i].toLowerCase();
        if (p == 'versions' || p == 'libraries' || p == 'assets') {
          idx = i;
          break;
        }
      }
      if (idx < 0) continue;
      rel = parts.sublist(idx).join('/');
      final out = safeModpackTarget(dst, rel);
      if (out == null) throw Exception('整合包含非法文件路径：$rel');
      final bytes = f.content;
      final of = File(out);
      if (of.existsSync() && of.lengthSync() == bytes.length) continue;
      of.parent.createSync(recursive: true);
      of.writeAsBytesSync(bytes);
      written++;
    }
    return written;
  } finally {
    input.close();
  }
}

const Set<String> _kGameRootDirs = {'versions', 'libraries', 'assets'};
const Set<String> _kClientRootDirs = {
  'mods',
  'config',
  'resourcepacks',
  'shaderpacks',
  'saves',
  'options.txt',
  'optionsof.txt',
};

/// 完整包专用：把 `.minecraft/` 下的客户端文件（mods/config/资源包等）
/// 映射到目标游戏根。versions/libraries/assets 已由 [extractBundledGameRoot]
/// 写好，这里跳过，避免重复解压。
int installFullPackClientFiles(String archivePath, String dst) {
  final input = InputFileStream(archivePath);
  try {
    final zip = decodeZipTolerant(input);
    var written = 0;
    for (final f in zip.files) {
      final n = f.name.replaceAll('\\', '/');
      if (n.endsWith('/')) continue;
      final lower = n.toLowerCase();
      if (lower.startsWith('server-overrides/') ||
          lower.contains('/server-overrides/')) {
        continue;
      }
      final parts = n.split('/');
      var rel = n;
      final dotMc = parts.indexWhere((p) => p.toLowerCase() == '.minecraft');
      if (dotMc >= 0 && dotMc < parts.length - 1) {
        rel = parts.sublist(dotMc + 1).join('/');
      } else {
        final ov = parts.indexWhere((p) =>
            p.toLowerCase() == 'overrides' ||
            p.toLowerCase() == 'client-overrides');
        if (ov >= 0 && ov < parts.length - 1) {
          rel = parts.sublist(ov + 1).join('/');
        } else if (parts.length > 1 &&
            !_kClientRootDirs.contains(parts.first.toLowerCase()) &&
            !_kGameRootDirs.contains(parts.first.toLowerCase())) {
          // 顶层整合包目录名（如「沉浸战斗v4.1完整包/」）。
          rel = parts.sublist(1).join('/');
        }
      }
      final relParts = rel.split('/');
      final first = relParts.first.toLowerCase();
      if (_kGameRootDirs.contains(first)) {
        // `versions/<id>/mods|config|资源包…` 是「按版本隔离」的完整包：
        // 客户端文件就放在版本目录里。只跳过版本本体（json/jar/assets）与
        // 顶层 libraries/assets，不能把这一层也当游戏根整段丢掉——否则装完
        // 有 versions/assets/libraries，却一个 mod 都没有。
        final versionLocal = first == 'versions' &&
            relParts.length >= 4 &&
            _kClientRootDirs.contains(relParts[2].toLowerCase());
        if (!versionLocal) continue;
      }
      final out = safeModpackTarget(dst, rel);
      if (out == null) throw Exception('整合包含非法文件路径：$rel');
      final bytes = f.content;
      final of = File(out);
      if (of.existsSync() && of.lengthSync() == bytes.length) continue;
      of.parent.createSync(recursive: true);
      of.writeAsBytesSync(bytes);
      written++;
    }
    return written;
  } finally {
    input.close();
  }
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
  /// 外层阶段会话的暂停门：传给本体/加载器/整合包文件下载。
  Future<void> Function()? gate,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  StageReporter? onStage,
  void Function(List<String> paths)? onOptionalMods,

  /// 与一键汉化共用的 CurseForge 直链缓存（同一 dataDir 文件）。
  CfLinkCache? linkCache,

  /// 用户勾选后连 optional Mod 一起装。
  bool includeOptionalMods = false,

  /// 仅补下：跳过游戏本体/加载器准备与版本校验，只把 Mod 与 overrides
  /// 落到目标目录；之后点「继续安装」会复用这些文件，不重复下载。
  bool fetchOnly = false,

  /// 数据目录：用于把「汉化工作目录」加入 Mod 复用来源。
  ///
  /// 一键汉化会先把包解开、把整套 Mod 下到 `modpack_work/<包名>`；安装时
  /// 与汉化共用 [LocalModIndex] 判定，命中就复制过来，不重新下载，也不会
  /// 覆盖已经汉化过的 jar。为空时只复用目标目录与 [searchRoots]。
  String dataDir = '',
}) async {
  final req = await readPackRequirementInIsolate(archivePath);
  final rootProblem = installRootProblem(installRoot);
  if (rootProblem != null) throw InstallRootException(rootProblem);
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

  // 仅补下模式：游戏环境留到「继续安装」时再准备。
  // 已下载文件靠 NetFile 的哈希/大小校验复用，重跑不会重复下 600MB。
  if (fetchOnly) {
    gameSource = GameRootSource.reused; // 仅表示「目标目录已有待装文件」
    report('游戏本体', 1, 1, '仅补下模式：跳过游戏环境准备');
    report('加载器', 1, 1, '仅补下模式：跳过加载器');
  }

  // ① 整合包自带游戏根 —— 优先解压使用。
  if (!fetchOnly && req.bundled) {
    report('游戏本体', 0, 1, '整合包自带游戏版本，正在后台解压');
    await extractBundledGameRootWithRetry(
      archivePath,
      target,
      onRetry: (a, e) => report('游戏本体', 0, 1, '解压被占用，第 $a 次重试…'),
    );
    // 部分完整包版本 json 的 assets 字段留空，按包内实际索引补上，避免
    // 被 instance 体检误判为「环境不完整」而再次联网下载原版。文件遍历与
    // JSON 编解码是同步重活，走 runCpuTask 下放后台（测试环境自动回退）。
    await runCpuTask(() => normalizeBundledAssetIndexes(target));
    ready = hasManifestLoader(target, req);
    if (ready) {
      gameSource = GameRootSource.bundled;
      report('游戏本体', 1, 1, '整合包自带游戏版本已就绪');
      // 自带版本已含加载器，无需再走下载分支；显式标完成避免进度条挂 0%。
      report('加载器', 1, 1, '整合包自带加载器');
    }
  }

  // ② 本地已有完全相同的版本 + 加载器 —— 整棵复制（快、省流量、不串包）。
  if (!fetchOnly && !ready) {
    final exact = findExactInstance(searchRoots, req);
    if (exact != null) {
      report('游戏本体', 0, 1, '复制已安装的版本 ${exact.id}');
      // 整棵复制在 isolate 里跑：几千个文件同步读写会冻住界面。
      await copyGameRootInIsolate(
        gameRootOfInstance(exact) ??
            exact.dir.substring(0, exact.dir.lastIndexOf('$sep' 'versions$sep')),
        target,
        exact.id,
      );
      ready = hasManifestLoader(target, req);
      if (ready) {
        gameSource = GameRootSource.copied;
        report('游戏本体', 1, 1, '已复制本地同版本 ${exact.id}');
        report('加载器', 1, 1, '本地版本已含加载器');
      }
    }
  }

  // ③ 上面的实例已经就位（例如目标目录本身就是游戏根）——直接复用。
  // 但必须与清单一致：目标目录里躺着的可能只是上一次失败安装留下的
  // 原版 1.20.1，照样「有实例」，若无条件复用就会跳到装 Mod、
  // 静默跳过清单要求的 Forge，装完点启动才暴露成「缺加载器」。
  if (!fetchOnly && !ready) {
    final existing = scanInstances(target);
    if (hasManifestLoader(target, req)) {
      ready = true;
      gameSource = GameRootSource.reused;
      report('游戏本体', 1, 1, '复用目标目录版本');
      report('加载器', 1, 1, '复用目标目录加载器');
    } else if (existing.isNotEmpty) {
      report(
        '加载器',
        0,
        1,
        '目标目录的 ${existing.first.id} 与清单不一致，按清单补装 '
        '${req.loader} ${req.loaderVersion}',
      );
    }
  }

  // Mod + overrides 安装封装成独立任务：串行路径直接 await，下载分支里
  // 提前启动与原版 / 加载器并行。
  Future<(int, String)> runPackFiles({
    required bool requireVersion,
    bool Function()? cancelFn,
  }) async {
    final stop = cancelFn ?? cancel;
    report('整合包文件', 0, 1, '安装 mods 与 overrides');
    // 外层「整合包文件」跟随内层明细推进（下载 Mod / 解压 overrides…）。
    final packAgg = StageAggregator(report, '整合包文件');
    // Mod 复用来源与汉化页保持一致：目标目录、本地游戏根，以及这个包的
    // 汉化工作目录（`modpack_work/<包名>`）。汉化时下好的 jar 直接复制，
    // 已汉化的 jar 也原样保留，不再按清单 hash 重下覆盖。
    final reuseRoots = <String>{
      target,
      ...searchRoots,
      if (dataDir.trim().isNotEmpty) modpackWorkDir(dataDir, req.name),
    }..removeWhere((r) => r.trim().isEmpty);
    // 完整包没有 modrinth/manifest 清单，installModpack 会直接拒绝；
    // 这里的 mods/config/资源包都在 .minecraft/ 下，按完整包专用路径落盘。
    final (int count, String name) = req.fullPack
        ? (await installFullPackClientFilesWithRetry(
            archivePath,
            target,
            onRetry: (a, e) =>
                report('整合包文件', 0, 1, '解压被占用，第 $a 次重试…'),
          ), req.name)
        : await installModpack(
            archivePath,
            target,
            manager: DownloadManager.instance,
            versionRoots: [target, ...searchRoots],
            reuseModRoots: reuseRoots.toList(),
            gate: gate,
            onProgress: (p) {
              packAgg.feed(p.stage, p.done, p.total, p.message);
              report(p.stage, p.done, p.total, p.message);
            },
            cancel: stop,
            onFailures: onFailures,
            onMissing: onMissing,
            onOptionalMods: onOptionalMods,
            linkCache: linkCache,
            includeOptionalMods: includeOptionalMods,
            requireVersion: requireVersion,
          );
    report('整合包文件', 1, 1, '已安装 $count 个文件');
    packAgg.complete('已安装 $count 个文件');
    return (count, name);
  }

  (int, String)? parallelPackResult;

  // ④ 都没有：按依赖重新下载原版 + 对应加载器。
  if (!fetchOnly && !ready) {
    if (req.mcVersion.isEmpty) {
      throw Exception('整合包未声明 Minecraft 版本，无法自动准备游戏环境');
    }
    // ③.5 本地有同 MC 版本、但加载器版本不同：libraries 与 assets 和加载器
    // 无关，先整棵搬过来。installVanilla 对已存在的库与资源会跳过，于是这里
    // 从「重下 600MB 原版资源」变成「只补加载器」。
    // 典型的踩坑场景：同一页上一键汉化刚补下过 1.20.1，安装时却因为加载器
    // 小版本差一位就整套重下。
    final reuseSource = findReusableVanillaSource(searchRoots, req.mcVersion);
    final sharedRoot = reuseSource?.root;
    final sharedLabel = reuseSource?.label ?? '';
    // 外层「游戏本体」按内层子阶段取平均推进，避免外层一直 0% 像卡死。
    final gameAgg = StageAggregator(report, '游戏本体');
    if (sharedRoot != null) {
      gameAgg.feed('复用原版资源', 0, 1, '复用 $sharedLabel 的库与资源文件');
      // 400~600 MB 的 libraries/assets 复制放 isolate，避免安装页假死。
      final copied =
          await copySharedVanillaRootInIsolate(sharedRoot, target, req.mcVersion);
      if (copied > 0) {
        gameAgg.feed(
          '复用原版资源',
          1,
          1,
          '已复用 $copied 个文件，只需补客户端与加载器',
        );
      }
    }
    gameAgg.feed('客户端', 0, 1, '下载原版 ${req.mcVersion}');
    final versions = await fetchVersionManifest(source, cancel: cancel);
    final rv = versions.firstWhere(
          (v) => v.id == req.mcVersion,
          orElse: () => throw Exception('版本清单里没有 ${req.mcVersion}'),
        );

    final loader = _normalizeLoader(req.loader);
    final needForge = loader == 'forge' || loader == 'neoforge';

    // ---- 并行下载：原版、Forge 准备（installer / 映射 / 支持库）、
    // Mod + overrides 互不依赖，同时开跑，总时长取决于最慢一路（PCL 同款）。
    // 任一任务失败立即置 aborted，兄弟任务在下一个取消检查点退出，
    // 等全部收尾后抛出第一个错误，不留后台孤儿任务继续写盘。
    var aborted = false;
    bool stop() => cancel?.call() == true || aborted;
    Object? firstError;
    StackTrace? firstStack;
    Future<T?> guard<T>(Future<T> future) async {
      try {
        return await future;
      } catch (e, st) {
        if (firstError == null) {
          firstError = e;
          firstStack = st;
        }
        aborted = true;
        return null;
      }
    }

    // Mod 与 overrides 立刻开下，不等游戏本体和加载器。
    // requireVersion=false：清单要求的 MC 版本正在由本流程并行安装。
    final packJob = req.fullPack
        ? null
        : guard(runPackFiles(requireVersion: false, cancelFn: stop));

    // 原版依赖库与 Forge 支持库预取会并行跑，且两边的库文件大面积重叠
    // （Forge 的 version.json 里就含整套 Minecraft 库）。共用同一个下载
    // 协调器把「同一条目标路径」串行化，避免两个任务同时写同一个 .part
    // 互相删文件，最后双双校验失败。
    final fileCoord = DownloadCoordinator();

    Future<bool?>? vanillaJob;
    Future<PreparedForgeInstaller?>? forgePrepJob;
    StageAggregator? loaderAgg;
    if (needForge) {
      report('加载器', 0, 1, '安装 ${loader.toUpperCase()} ${req.loaderVersion}');
      loaderAgg = StageAggregator(report, '加载器');
      final agg = loaderAgg;
      forgePrepJob = guard(prepareForgeInstaller(
        target,
        mcVersion: req.mcVersion,
        loaderVersion: req.loaderVersion,
        javaPath: javaPath,
        neoForge: loader == 'neoforge',
        source: source,
        onProgress: (p) {
          agg.feed(p.stage, p.done, p.total, p.message);
          report(p.stage, p.done, p.total, p.message);
        },
        cancel: stop,
        gate: gate,
        coordinator: fileCoord,
      ));
    }
    vanillaJob = guard(installVanilla(
      target,
      rv,
      source,
      onProgress: (p) {
        gameAgg.feed(p.stage, p.done, p.total, p.message);
        report(p.stage, p.done, p.total, p.message);
      },
      cancel: stop,
      gate: gate,
      coordinator: fileCoord,
    ).then((_) => true));

    Future<Never> failFast() async {
      aborted = true;
      await Future.wait<void>([
        if (vanillaJob != null) vanillaJob.then((_) {}),
        if (forgePrepJob != null) forgePrepJob.then((_) {}),
        if (packJob != null) packJob.then((_) {}),
      ]);
      if (firstError != null) {
        Error.throwWithStackTrace(
          firstError!,
          firstStack ?? StackTrace.current,
        );
      }
      throw Exception('整合包安装失败');
    }

    final vanillaOk = await vanillaJob;
    if (vanillaOk != true || firstError != null) {
      await failFast();
    }
    gameAgg.complete('原版 ${req.mcVersion} 就绪');

    if (needForge) {
      final prep = await forgePrepJob;
      if (prep == null || firstError != null) {
        await failFast();
      }
      final agg = loaderAgg!;
      final runOk = await guard(runForgeInstaller(
        target,
        prep,
        mcVersion: req.mcVersion,
        onProgress: (p) {
          agg.feed(p.stage, p.done, p.total, p.message);
          report(p.stage, p.done, p.total, p.message);
        },
        cancel: stop,
      ).then((_) => true));
      if (runOk != true || firstError != null) {
        await failFast();
      }
      agg.complete('${loader.toUpperCase()} 安装完成');
    } else if (loader == 'fabric' || loader == 'quilt') {
      report('加载器', 0, 1, '安装 ${loader.toUpperCase()}');
      final agg = StageAggregator(report, '加载器');
      final fabOk = await guard(installFabricLike(
        target,
        mcVersion: req.mcVersion,
        quilt: loader == 'quilt',
        loaderVersion: req.loaderVersion,
        source: source,
        onProgress: (p) {
          agg.feed(p.stage, p.done, p.total, p.message);
          report(p.stage, p.done, p.total, p.message);
        },
        cancel: stop,
        gate: gate,
        coordinator: fileCoord,
      ).then((_) => true));
      if (fabOk != true || firstError != null) {
        await failFast();
      }
      agg.complete('${loader.toUpperCase()} 安装完成');
    }
    if (loader == 'vanilla') {
      report('加载器', 1, 1, '原版无需加载器');
    }

    if (packJob != null) {
      final res = await packJob;
      if (res == null || firstError != null) {
        await failFast();
      }
      parallelPackResult = res;
    }
    gameSource = GameRootSource.downloaded;
  }

  final (int count, String name) = parallelPackResult ??
      await runPackFiles(requireVersion: !fetchOnly);
  // 把清单里的版本要求留在包根：启动时若加载器仍缺（例如这次是「仅补下」），
  // 一键补装按清单装 forge-47.4.0，而不是去取该 MC 版本的最新 Forge。
  writePackRequirement(target, req);
  // 作者常在 options.txt 里启用包内没带的资源包（TheFool 有 7 条指向不存在的
  // `resources/xxx.zip`）。装完静默剔除这些空条目，避免游戏内报错刷屏。
  // 只删确认不存在的，判定失败一律保留。
  final pruned = pruneMissingResourcePacks(target);
  if (pruned.isNotEmpty) {
    report(
      '整合包文件',
      1,
      1,
      '已清理 ${pruned.length} 个不存在的资源包引用',
    );
  }
  report('完成', 1, 1, '已安装 $name → ${_baseName(target)}');
  return SelfContainedResult(
    fileCount: count,
    name: name,
    targetDir: target,
    source: gameSource,
  );
}
