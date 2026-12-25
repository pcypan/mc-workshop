/// .minecraft 目录定位与实例（`versions/<id>`）盘点。
///
/// 纯 Dart，供启动器 UI 与启动链路共用。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import '../core/app_config.dart';
import '../core/modpack.dart' show parseFullPackVersionText;

/// 版本隔离模式，完全对齐 PCL2 的 LaunchArgumentIndie 五档 + 默认态。
///
/// PCL2 的规则是**只看版本自身属性**，不看磁盘上有没有 mods：
/// 可装 Mod（Forge / NeoForge / Fabric / Quilt / LiteLoader / OptiFine）
/// 或非正式版（快照 / 远古 / 愚人节）才隔离。PCL 的出厂默认是
/// 「仅可安装 Mod 的版本」，所以 [kIsolationAuto] 直接等同 [kIsolationModded]。
///
/// 唯一的例外是自包含整合包的包根（`<.minecraft>/versions/<包名>`，
/// 内部还有一层 versions，所以根目录不是标准 `.minecraft`）：它本身就是
/// game_directory，mods/存档都在包根，再按 `versions/<id>/` 隔离会读不到
/// 内容。这类根由 [isStandardMinecraftRoot] 拦掉，等价于 PCL 的「版本独立」
/// ——mods 与游戏目录始终同一个根。旧布局 `<安装目录>/installed/<包名>`
/// 同样按此处理，升级时会自动搬进新位置。
const int kIsolationAuto = -1; // 默认：同 PCL「仅可安装 Mod 的版本」
const int kIsolationOff = 0;
const int kIsolationModded = 1; // 仅可装 Mod 的版本
const int kIsolationSnapshot = 2; // 仅非正式版（快照 / 远古）
const int kIsolationBoth = 3; // 可装 Mod + 非正式版
const int kIsolationAll = 4;
const List<int> kIsolationModes = [
  kIsolationAuto,
  kIsolationOff,
  kIsolationModded,
  kIsolationSnapshot,
  kIsolationBoth,
  kIsolationAll,
];

/// 隔离判定的纯逻辑核心，逐档对照 PCL 的 VersionArgumentIndie。
///
/// `modded` 即 PCL 的 `Version.HasMod`：装过任一加载器就算可安装 Mod；
/// `informal` 即 PCL 的 `IsSnapshot`（type != release，含 old_alpha/beta）。
bool isolationFor({
  required String loader,
  required String type,
  required int mode,
}) {
  final modded = loader.isNotEmpty && loader != 'vanilla';
  final informal = type.isNotEmpty && type != 'release';
  switch (mode) {
    case kIsolationOff:
      return false;
    case kIsolationModded:
      return modded;
    case kIsolationSnapshot:
      return informal;
    case kIsolationBoth:
      return modded || informal;
    case kIsolationAll:
      return true;
    default:
      // auto = PCL 出厂默认「仅可安装 Mod 的版本」
      return modded;
  }
}

/// 某个实例在当前模式下是否启用版本隔离。
bool shouldIsolateVersion(InstanceInfo inst, int mode) =>
    isolationFor(loader: inst.loader, type: inst.type, mode: mode);

/// 该目录是不是标准 Minecraft 根（PCL 的 `.minecraft` 语义）。
///
/// 两类算标准根：
/// - 目录名就是 `.minecraft` / `minecraft`（PCL、HMCL 的默认布局）；
/// - 等于软件安装目录（原版下载的默认目标，版本落在 `<安装目录>/versions`）。
///
/// 其余一律视作自包含整合包的包根（`<.minecraft>/versions/<包名>`，旧布局为
/// `<安装目录>/installed/<包名>`）：包根自带 libraries/assets/versions，
/// 本身就是 game_directory，等同于 PCL 的「版本独立」，不能再套一层版本
/// 隔离，否则 mods/存档会指向空的 `versions/<id>/`。
bool isStandardMinecraftRoot(String path, {String? installDir}) {
  final norm = _normPath(path);
  if (norm.isEmpty) return false;
  final name = norm.split('/').last.toLowerCase();
  if (name == '.minecraft' || name == 'minecraft') return true;
  final install = _normPath(installDir ?? AppConfig.appInstallDir());
  return install.isNotEmpty && norm == install;
}

String _normPath(String p) =>
    p.trim().replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '').toLowerCase();

/// 实例在当前模式下**实际生效**的隔离（含自包含包根例外）。
///
/// 所有「mods/存档/资源包该放哪」的判断都走这里，避免统计口径与启动口径打架。
bool effectiveIsolation(String minecraftDir, InstanceInfo inst, int mode) {
  if (isStandardMinecraftRoot(minecraftDir)) {
    return shouldIsolateVersion(inst, mode);
  }
  return _packVersionIsolated(minecraftDir, inst.dir);
}

/// 自包含整合包根里，这个版本是否「版本独立」。
///
/// 包根本身是游戏根，所以不能套用 .minecraft 的五档规则；但解压出来的
/// 整合包有两种铺法，得看磁盘实际结构：
/// - mods / config / options.txt 都在 `versions/<id>/` 里 → 版本独立，
///   读版本目录（不认这一条会显示「0 个模组」，进游戏也看不到模组）；
/// - 这些都在包根、版本目录只有 jar+json → 整包共享，读包根。
///
/// 判据用 `versions/<id>/mods` 是否存在，与 PCL 安装整合包时的铺开方式一致。
bool _packVersionIsolated(String mcDir, String instanceDir) {
  final dir = instanceDir.trim();
  if (dir.isEmpty) return false;
  try {
    return Directory('$dir${Platform.pathSeparator}mods').existsSync();
  } catch (_) {
    return false;
  }
}

/// 隔离时把游戏目录（PCL 的 game_directory）指向版本目录。
///
/// 自包含包根不做隔离：它自己就是游戏根，隔离会把 game_directory 指到空的
/// `versions/<id>/`，存档/配置全读不到。
String gameDirectoryFor(String minecraftDir, InstanceInfo inst, int mode) =>
    effectiveIsolation(minecraftDir, inst, mode) ? inst.dir : minecraftDir;

/// 在独立 isolate 里盘点 versions/ 下的实例，避免点选版本时同步读 json + 列
/// 模组目录占住 UI 线程。闭包写在顶层，只捕获 String 纯数据（不捕获 this）。
Future<List<InstanceInfo>> scanInstancesInIsolate(
  String minecraftDir, {
  int isolation = kIsolationAuto,
}) => Isolate.run(() => scanInstances(minecraftDir, isolation: isolation));

/// 一个已安装的游戏实例（`versions/<id>`）。
class InstanceInfo {
  final String id;
  final String dir; // `versions/<id>` 绝对路径
  final String jsonPath;

  /// 该实例所属的游戏根（`libraries` / `assets` / `versions` 的父目录）。
  ///
  /// 标准实例就是 `.minecraft`；自包含整合包的实例是包根
  /// （`<.minecraft>/versions/<包名>`）。为空时由 [gameRoot] 从 [dir] 推导。
  final String root;
  final String mcVersion;
  final String loader; // vanilla / NeoForge / Forge / Fabric / Quilt / OptiFine
  final String loaderVersion;
  final String type; // release / snapshot / old_beta …
  final int javaMajor; // json 声明需要的 Java 大版本，0 = 未声明
  final bool hasClientJar;
  final bool hasAssetIndex;
  final int missingLibraries;
  final int totalLibraries;
  final int modsEnabled;
  final int modsDisabled;
  final int sizeBytes;
  final DateTime? lastModified;
  final bool isolatedMods; // mods 是否在 `versions/<id>`/mods

  const InstanceInfo({
    required this.id,
    required this.dir,
    required this.jsonPath,
    this.root = '',
    required this.mcVersion,
    required this.loader,
    required this.loaderVersion,
    required this.type,
    required this.javaMajor,
    required this.hasClientJar,
    required this.hasAssetIndex,
    required this.missingLibraries,
    required this.totalLibraries,
    required this.modsEnabled,
    required this.modsDisabled,
    required this.sizeBytes,
    required this.lastModified,
    required this.isolatedMods,
  });

  /// 实例所属游戏根：优先用扫描时记下的 [root]，否则从 [dir] 反推
  /// （`<root>/versions/<id>` → `<root>`）。
  ///
  /// 启动组装参数、补全缺失文件、检查 assets 都必须认这个根：
  /// 自包含整合包的 `libraries` / `assets` 在包根，不在 `.minecraft`。
  String get gameRoot {
    if (root.isNotEmpty) return root;
    final sep = Platform.pathSeparator;
    final i = dir.lastIndexOf('${sep}versions$sep');
    return i > 0 ? dir.substring(0, i) : dir;
  }

  /// 是否具备启动的最低条件（缺库交给「补全」处理）。
  bool get launchable => hasClientJar && hasAssetIndex && missingLibraries == 0;

  /// 实例名（PCL 口径）：版本文件夹名。
  ///
  /// PCL2 的 `McInstance.Name` 就是 `versions\<文件夹名>` 的最后一段
  /// （`PathUtils.GetLastPart(PathVersion)`），加载器与游戏版本另存为
  /// `ModLoaders` / `VanillaName`，从不拼进名字里。
  ///
  /// 不能在这里拼「加载器 + MC 版本」：同一套 Forge 1.20.1 装两份
  /// （复制实例、不同整合包）会得到一模一样的字符串，列表里无法区分。
  String get displayName => id;

  /// 版本信息标签：加载器 + 游戏版本。仅作副标题/日志补充，**不保证唯一**。
  String get versionLabel {
    if (loader == 'vanilla') return '原版 $mcVersion';
    final v = loaderVersion.isEmpty ? '' : ' $loaderVersion';
    return '$loader$v · $mcVersion';
  }
}

/// 目录探测结果：可能是 .minecraft 根，也可能是包含多个实例的 PCL 目录。
class MinecraftDirProbe {
  final String path;
  final int instanceCount;
  final bool looksLikeMinecraft;
  const MinecraftDirProbe(
    this.path,
    this.instanceCount,
    this.looksLikeMinecraft,
  );
}

/// 从一堆候选里挑出所有「像 .minecraft」的目录（含 versions 子目录即算）。
///
/// [preferred] 是用户已保存的路径，永远排第一。
List<MinecraftDirProbe> discoverMinecraftDirs({String preferred = ''}) {
  final env = Platform.environment;
  final cands = <String>[];
  void add(String p) {
    final t = p.trim();
    if (t.isEmpty) return;
    if (!cands.contains(t)) cands.add(t);
  }

  if (preferred.isNotEmpty) add(preferred);
  final appData = env['APPDATA'];
  if (appData != null) add('$appData\\.minecraft');
  final userProfile = env['USERPROFILE'];
  if (userProfile != null) {
    add('$userProfile\\.minecraft');
    add('$userProfile\\Documents\\minecraft');
  }
  // PCL2 常见布局：<盘>:\PCL2\.minecraft、<盘>:\PCL\.minecraft
  for (final drive in const ['C', 'D', 'E', 'F', 'G']) {
    add('$drive:\\PCL2\\.minecraft');
    add('$drive:\\PCL\\.minecraft');
    add('$drive:\\.minecraft');
    add('$drive:\\Minecraft\\.minecraft');
  }
  final out = <MinecraftDirProbe>[];
  for (final c in cands) {
    final d = Directory(c);
    if (!d.existsSync()) continue;
    final versions = Directory('$c${Platform.pathSeparator}versions');
    final isMc = d.listSync().any(
      (e) =>
          e is File && e.path.toLowerCase().endsWith('launcher_profiles.json'),
    );
    var count = 0;
    if (versions.existsSync()) {
      for (final e in versions.listSync()) {
        if (e is! Directory) continue;
        final name = e.path.split(Platform.pathSeparator).last;
        if (File('${e.path}${Platform.pathSeparator}$name.json').existsSync()) {
          count++;
        }
      }
    }
    if (isMc || count > 0 || versions.existsSync()) {
      out.add(MinecraftDirProbe(c, count, isMc));
    }
  }
  out.sort((a, b) {
    if (a.path == preferred) return -1;
    if (b.path == preferred) return 1;
    return b.instanceCount.compareTo(a.instanceCount);
  });
  return out;
}

/// 路径是否就是某个游戏根的 `versions` 目录。
///
/// `modpackInstallRoot()` 的默认值是 `<安装目录>/.minecraft/versions`：它是
/// **放各个整合包包根的父目录**，既不是游戏根，也不是某个实例。拿它当游戏根
/// 去装原版/加载器，会在里面再长出 `assets`、`libraries`、`versions` 三份孤儿
/// 目录；拿它当实例目录去读 `mods`，则永远读到空。
bool isVersionsDirPath(String path) {
  final parts = path
      .replaceAll('\\', '/')
      .split('/')
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return false;
  return parts.last.toLowerCase() == 'versions';
}

/// 把「被指到实例目录上」的游戏根还原成它真正的 `.minecraft` 根。
///
/// 版本管理里自包含整合包条目的 `root` 是包内实例目录
/// （`<.minecraft>/versions/<包名>`），它里面又有一层 `versions/<版本>`。
/// 旧版本点选这类条目时把 `e.root` 直接写回 `minecraftDir`，整体游戏目录
/// 就被指到单个实例上：之后「资源下载到游戏目录 / 补依赖 / 启动」全从这个
/// 实例里找 `versions`，别家整合包在启动页「凭空消失」。
///
/// 按磁盘事实还原：从路径上**最外层**的 `versions` 段开始看，只要这个目录
/// 里至少有一个有效实例 —— 直接版本 `<id>/<id>.json`，或自包含包根
/// `<包名>/versions/<版本>/<版本>.json` —— 就说明这个 `versions/` 属于某个
/// 游戏根，游戏根就是它上一级。常规 `.minecraft` 根（路径里没有 `versions`
/// 段）原样返回；不存在的路径原样返回；不在这里造目录。
String gameRootForDir(String dir) {
  final t = dir.trim();
  if (t.isEmpty) return t;
  final sep = Platform.pathSeparator;
  final slashNorm = t.replaceAll('\\', '/');
  final isUnc = slashNorm.startsWith('//');
  final isPosixAbs = slashNorm.startsWith('/') && !isUnc;
  final drive = RegExp(r'^([A-Za-z]:)(?:/|$)').firstMatch(slashNorm)?.group(1);
  final parts = slashNorm
      .replaceAll(RegExp(r'/+$'), '')
      .split('/')
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.isEmpty) return t;

  String assemble(int count) {
    if (count <= 0) return t;
    final segs = parts.sublist(0, count);
    if (drive != null) {
      // 盘符根（D:）必须保留成 D:\，不能拼成相对当前目录的 D:。
      if (segs.length <= 1) return '$drive$sep';
      return segs.join(sep);
    }
    if (isUnc) return '$sep$sep${segs.join(sep)}';
    if (isPosixAbs) return '$sep${segs.join(sep)}';
    return segs.join(sep);
  }

  bool hasValidEntryInVersions(String versionsPath) {
    final versions = Directory(versionsPath);
    if (!versions.existsSync()) return false;
    try {
      for (final e in versions.listSync()) {
        if (e is! Directory) continue;
        final name = e.path.split(sep).last;
        if (File('${e.path}$sep$name.json').existsSync()) return true;
        // 自包含包根：<包名>/versions/<版本>/<版本>.json
        final nested = Directory('${e.path}${sep}versions');
        if (!nested.existsSync()) continue;
        try {
          for (final ne in nested.listSync()) {
            if (ne is! Directory) continue;
            final nid = ne.path.split(sep).last;
            if (File('${ne.path}$sep$nid.json').existsSync()) return true;
          }
        } catch (_) {
          // 单个包根读不到就跳过
        }
      }
    } catch (_) {
      // 读不到就当这里不是有效 versions 目录
    }
    return false;
  }

  // 从最外层 versions 段开始，避免自包含包根的内层 versions 把目录停在包根。
  for (var i = 1; i < parts.length; i++) {
    if (parts[i].toLowerCase() != 'versions') continue;
    final versionsPath = assemble(i + 1);
    if (hasValidEntryInVersions(versionsPath)) {
      return assemble(i);
    }
  }
  return t;
}

/// 「补依赖 / 导出」默认用的工作目录：当前实例 → 游戏根 → [fallback]。
///
/// 绝不会返回某个游戏根的 `versions` 父目录（见 [isVersionsDirPath]）：那里
/// 是各个整合包包根的容器，把原版/加载器装进去会生成 `assets`、`libraries`、
/// `versions` 三份孤儿目录，读 `mods` 也永远读空。
String defaultWorkDirFor(
  String minecraftDir,
  String selectedVersion, {
  String fallback = '',
}) {
  final sep = Platform.pathSeparator;
  final root = gameRootForDir(minecraftDir);
  if (root.isNotEmpty) {
    final sel = selectedVersion.trim();
    if (sel.isNotEmpty) {
      final inst =
          '$root$sep'
          'versions$sep$sel';
      if (Directory(inst).existsSync()) return inst;
    }
    return root;
  }
  return fallback;
}

/// 扫描 versions/ 下所有可识别实例，按最后修改时间倒序。
///
/// [isolation] 是版本隔离模式（PCL 五档，默认 auto = PCL 默认档）：
/// 只影响 mods 数统计读哪个目录——隔离的版本读 `versions/<id>/mods`，
/// 共享的版本读 `.minecraft/mods`。启动时的 game_directory 在
/// [gameDirectoryFor] 里按同一模式计算，两边口径必须一致。
List<InstanceInfo> scanInstances(
  String minecraftDir, {
  int isolation = kIsolationAuto,
}) {
  final sep = Platform.pathSeparator;
  final versionsDir = Directory('$minecraftDir${sep}versions');
  if (!versionsDir.existsSync()) return const [];
  final out = <InstanceInfo>[];
  void addFrom(String root, Directory dir) {
    final name = dir.path.split(sep).last;
    final jsonPath = '${dir.path}$sep$name.json';
    final jf = File(jsonPath);
    try {
      out.add(_inspectInstance(root, dir.path, name, jf, isolation: isolation));
    } catch (_) {
      // 单个实例 json 损坏不应让整个列表不可用。
      out.add(
        InstanceInfo(
          id: name,
          dir: dir.path,
          jsonPath: jsonPath,
          root: root,
          mcVersion: name,
          loader: 'unknown',
          loaderVersion: '',
          type: 'unknown',
          javaMajor: 0,
          hasClientJar: false,
          hasAssetIndex: false,
          missingLibraries: 0,
          totalLibraries: 0,
          modsEnabled: 0,
          modsDisabled: 0,
          sizeBytes: 0,
          lastModified: jf.lastModifiedSync(),
          isolatedMods: false,
        ),
      );
    }
  }

  for (final e in versionsDir.listSync()) {
    if (e is! Directory) continue;
    final name = e.path.split(sep).last;
    if (File('${e.path}$sep$name.json').existsSync()) {
      addFrom(minecraftDir, e);
      continue;
    }
    // 自包含整合包包根：目录本身不是版本（没有 `<包名>.json`），
    // 但里面还有一层 `versions/<版本>/<版本>.json`。
    // 不往下钻的话，装好的整合包在启动页「看不见」，玩家只能去 PCL 启动，
    // 而 PCL 用的是它自己那份库/资源口径，跟我们装的对不上。
    final inner = Directory('${e.path}${sep}versions');
    if (!inner.existsSync()) continue;
    for (final ie in inner.listSync()) {
      if (ie is! Directory) continue;
      final iid = ie.path.split(sep).last;
      if (File('${ie.path}$sep$iid.json').existsSync()) addFrom(e.path, ie);
    }
  }
  out.sort((a, b) {
    final ta = a.lastModified?.millisecondsSinceEpoch ?? 0;
    final tb = b.lastModified?.millisecondsSinceEpoch ?? 0;
    return tb.compareTo(ta);
  });
  return out;
}

InstanceInfo _inspectInstance(
  String mcDir,
  String dir,
  String id,
  File jsonFile, {
  int isolation = kIsolationAuto,
}) {
  final sep = Platform.pathSeparator;
  final json = Map<String, dynamic>.from(
    jsonDecode(jsonFile.readAsStringSync()) as Map,
  );

  // ---- 版本继承：Fabric/Quilt 等加载器 profile 只写 inheritsFrom，
  // 不含 clientVersion / jar / assets，关键字段都在父版本 json 里。
  // 不补齐的话会把 id 里的 loader 版本（如 0.20.1）误当成 MC 版本，
  // 且因找不到 jar / assets 而把实例判成不可启动。
  // 注意：只补子版本缺失的字段，保留子版本自己的 mainClass / libraries。
  final inheritsFrom = json['inheritsFrom'] as String?;
  if (inheritsFrom != null && inheritsFrom.isNotEmpty) {
    try {
      final parentFile = File(
        '$mcDir${sep}versions$sep$inheritsFrom$sep$inheritsFrom.json',
      );
      Map? parent;
      if (parentFile.existsSync()) {
        parent = jsonDecode(parentFile.readAsStringSync()) as Map;
        // javaVersion 也必须继承：Fabric 子版本自身不声明所需 Java，
        // 父版本 26.1.1 声明 majorVersion=25。漏掉会让启动器退回按 MC
        // 版本号猜的 Java 21，而 26.1.1 的 --sun-misc-unsafe-memory-access
        // 只有 Java 24+ 支持，结果退出码 1 且游戏日志一片空白。
        for (final key in const [
          'clientVersion',
          'jar',
          'assets',
          'javaVersion',
        ]) {
          if ((json[key] == null || '${json[key]}'.isEmpty) &&
              parent[key] != null) {
            json[key] = parent[key];
          }
        }
      }
      // 父版本自身也可能没有 clientVersion / jar（原版 json 常见）。
      // inheritsFrom 指向的就是权威 MC 版本 id，用它兜底，
      // 避免从子版本 id 里抠到 loader 版本（0.20.1）。
      if (json['clientVersion'] == null || '${json['clientVersion']}'.isEmpty) {
        json['clientVersion'] = inheritsFrom;
      }
      if (json['jar'] == null || '${json['jar']}'.isEmpty) {
        json['jar'] = inheritsFrom;
      }
    } catch (_) {
      // 父版本 json 损坏时仍用 inheritsFrom 兜底，交给后续体检判定。
      if (json['clientVersion'] == null || '${json['clientVersion']}'.isEmpty) {
        json['clientVersion'] = inheritsFrom;
      }
      if (json['jar'] == null || '${json['jar']}'.isEmpty) {
        json['jar'] = inheritsFrom;
      }
    }
  }

  // ---- 加载器识别：先看 id 命名，再看 libraries 坐标 ----
  var loader = 'vanilla';
  var loaderVersion = '';
  final libNames = <String>[];
  final rawLibs = json['libraries'];
  if (rawLibs is List) {
    for (final l in rawLibs) {
      if (l is Map && l['name'] is String) libNames.add(l['name'] as String);
    }
  }
  final lowerId = id.toLowerCase();
  String? libVersionWhere(String prefix, List<String> patterns) {
    for (final n in libNames) {
      if (!n.startsWith(prefix)) continue;
      for (final p in patterns) {
        if (n.contains(p)) {
          final parts = n.split(':');
          if (parts.length >= 3) return parts[2];
        }
      }
    }
    return null;
  }

  // 新式 Forge（1.17+，含 1.18.2/1.20.x）不再带 `net.minecraftforge:forge:` 坐标，
  // 改用 fmlloader / bootstraplauncher / JarJarSelector 等，且整合包常取中文名
  // （如「等价无尽机械」），id 里也没有 "forge" 字样。必须靠 mainClass + 这些
  // 特征库识别，否则会被误判成原版，启动时弹「mod 不会生效」的假提醒。
  final mainClass = (json['mainClass'] as String?) ?? '';
  final mainLower = mainClass.toLowerCase();
  bool hasLib(String prefix) => libNames.any((n) => n.startsWith(prefix));
  final isBootstrapForge =
      mainLower.contains('bootstraplauncher') ||
      hasLib('net.minecraftforge:fmlloader:') ||
      hasLib('cpw.mods:bootstraplauncher:') ||
      hasLib('net.minecraftforge:JarJarSelector:');

  if (lowerId.contains('neoforge') || hasLib('net.neoforged')) {
    loader = 'NeoForge';
    loaderVersion =
        libVersionWhere('net.neoforged:neoforge:', const ['neoforge']) ??
        _tailVersion(id, 'NeoForge');
  } else if (lowerId.contains('cleanroom') ||
      hasLib('com.cleanroommc:') ||
      mainLower.contains('cleanroom')) {
    // Cleanroom：1.12.2 的 Forge 分支（CleanroomMC），有自己的启动主类。
    // 必须排在 Forge 之前——它的 json 常同时带着 net.minecraftforge 痕迹。
    loader = 'Cleanroom';
    loaderVersion =
        _versionOfOrNull(libNames, 'com.cleanroommc:cleanroom:') ??
        _versionOfOrNull(libNames, 'com.cleanroommc:loader:') ??
        _tailVersion(id, 'cleanroom');
  } else if (lowerId.contains('forge') ||
      hasLib('net.minecraftforge:forge:') ||
      isBootstrapForge) {
    loader = 'Forge';
    loaderVersion =
        libVersionWhere('net.minecraftforge:forge:', const ['forge']) ??
        libVersionWhere('net.minecraftforge:fmlloader:', const ['fmlloader']) ??
        _tailVersion(id, 'Forge');
  } else if (lowerId.contains('liteloader') ||
      hasLib('com.mumfrey:liteloader:') ||
      mainLower.contains('liteloader')) {
    // LiteLoader：1.7.10 / 1.12.2 时代的老加载器，常与 Forge 共存。
    // 共存时上面已判成 Forge（Forge 是主加载器），这里只在纯 LiteLoader 时命中。
    loader = 'LiteLoader';
    loaderVersion =
        _versionOfOrNull(libNames, 'com.mumfrey:liteloader:') ??
        _tailVersion(id, 'LiteLoader');
  } else if (lowerId.contains('legacyfabric') ||
      lowerId.contains('legacy-fabric') ||
      lowerId.contains('legacy_fabric') ||
      hasLib('net.legacyfabric:')) {
    // Legacy Fabric：1.8.9～1.13.2 的 Fabric 分支，id 或库坐标带 legacy。
    loader = 'Legacy Fabric';
    loaderVersion =
        _versionOfOrNull(libNames, 'net.legacyfabric:fabric-loader:') ??
        _versionOfOrNull(libNames, 'net.fabricmc:fabric-loader:') ??
        '';
  } else if (lowerId.contains('ornithe') || hasLib('net.ornithemc:')) {
    // Ornithe：老版本（b1.7.3～1.14）的 Fabric 分支。
    loader = 'Ornithe';
    loaderVersion =
        _versionOfOrNull(libNames, 'net.ornithemc:ornithe-loader:') ??
        _versionOfOrNull(libNames, 'net.ornithemc:calibrated-loader:') ??
        _versionOfOrNull(libNames, 'net.fabricmc:fabric-loader:') ??
        '';
  } else if (lowerId.contains('babric')) {
    // Babric：Better than Adventure 的 Fabric 分支，库坐标仍是 fabric-loader。
    loader = 'Babric';
    loaderVersion = _versionOf(libNames, 'net.fabricmc:fabric-loader:');
  } else if (lowerId.contains('quilt') || hasLib('org.quiltmc')) {
    loader = 'Quilt';
    loaderVersion = _versionOf(libNames, 'org.quiltmc:quilt-loader:');
  } else if (lowerId.contains('fabric') || hasLib('net.fabricmc')) {
    loader = 'Fabric';
    loaderVersion = _versionOf(libNames, 'net.fabricmc:fabric-loader:');
  } else if (lowerId.contains('optifine') || mainLower.contains('optifine')) {
    loader = 'OptiFine';
    loaderVersion =
        _versionOfOrNull(libNames, 'optifine:OptiFine:') ??
        _versionOfOrNull(libNames, 'optifine:launcher:') ??
        _tailVersion(id, 'OptiFine');
  } else if (mainLower.contains('riftloader') ||
      lowerId.endsWith('-rift') ||
      lowerId.startsWith('rift-')) {
    // Rift：1.13 时代的短命加载器，只在 mainClass 或 id 明确带 rift 时认。
    loader = 'Rift';
  }

  // ---- 原版版本号：clientVersion 最可靠，其次从 id 里抠 x.y[.z] ----
  var mcVersion = (json['clientVersion'] as String?) ?? '';
  if (mcVersion.isEmpty) {
    final m = RegExp(r'(\d+\.\d+(?:\.\d+)?)').firstMatch(id);
    mcVersion = m?.group(1) ?? id;
  }
  // PCL/HMCL 完整包的版本 id 常是「Immersive Fight 4.1」这种名字，
  // 从 id 抠出来的是 4.1 而不是 MC 版本；版本 json 的 libraries 里
  // 才有 `1.20.1` / `forge-47.4.6`，用同一套解析规则纠正。
  if (json['clientVersion'] == null || '${json['clientVersion']}'.isEmpty) {
    try {
      final meta = parseFullPackVersionText(jsonFile.readAsStringSync());
      if (meta != null) mcVersion = meta.mcVersion;
    } catch (_) {}
  }

  final type = (json['type'] as String?) ?? 'release';
  var javaMajor = 0;
  final jv = json['javaVersion'];
  if (jv is Map && jv['majorVersion'] is num) {
    javaMajor = (jv['majorVersion'] as num).toInt();
  }

  // ---- 关键文件体检 ----
  final jarId = (json['jar'] as String?) ?? id;
  final clientJar = File('$mcDir${sep}versions$sep$jarId$sep$jarId.jar');
  final assetIndexId = (json['assets'] as String?) ?? '';
  final assetIndex = File(
    '$mcDir${sep}assets${sep}indexes$sep$assetIndexId.json',
  );

  var missingLibs = 0;
  final totalLibs = libNames.length;
  // 这里不重复实现规则过滤，只做「libraries 根目录整体缺失」的粗判；
  // 具体缺哪个 jar 由 LaunchPlan 在启动前精确统计。
  final libsDir = Directory('$mcDir${sep}libraries');
  if (!libsDir.existsSync()) missingLibs = -1;

  // ---- mods 统计（与启动同一口径：PCL 五档 + 自包含包根按包结构）----
  final versionMods = Directory('$dir${sep}mods');
  final globalMods = Directory('$mcDir${sep}mods');
  // 与 effectiveIsolation 保持同一判定：标准根走五档，包根看版本目录里
  // 有没有 mods（有就是版本独立）。两处口径分家会出现列表显示 0 个模组、
  // 实际启动却从版本目录加载的情况。
  final isolated = isStandardMinecraftRoot(mcDir)
      ? isolationFor(loader: loader, type: type, mode: isolation)
      : versionMods.existsSync();
  final modsDir = isolated ? versionMods : globalMods;
  var enabled = 0;
  var disabled = 0;
  if (modsDir.existsSync()) {
    for (final f in modsDir.listSync()) {
      if (f is! File) continue;
      final n = f.path.split(sep).last.toLowerCase();
      // 与 mod_manager.isDisabledName 同口径：包含 foo.jar.disabled.2
      // 这类顺延备份，否则实例卡片的模组数会比实际少。
      final isDisabled = RegExp(r'\.jar\.disabled(\.\d+)?$').hasMatch(n);
      if (!isDisabled && !n.endsWith('.jar')) continue;
      if (isDisabled) {
        disabled++;
      } else {
        enabled++;
      }
    }
  }

  return InstanceInfo(
    id: id,
    dir: dir,
    jsonPath: jsonFile.path,
    root: mcDir,
    mcVersion: mcVersion,
    loader: loader,
    loaderVersion: loaderVersion,
    type: type,
    javaMajor: javaMajor,
    hasClientJar: clientJar.existsSync(),
    hasAssetIndex: assetIndex.existsSync(),
    missingLibraries: missingLibs < 0 ? totalLibs : 0,
    totalLibraries: totalLibs,
    modsEnabled: enabled,
    modsDisabled: disabled,
    // 目录体积统计需要递归遍历整个版本目录（mods / 存档 / 资源包可达数 GB），
    // 实测每次点选版本都会触发，是「点版本卡顿」的主因，而该字段并无 UI 读取。
    // 保留字段以兼容 JSON/调用方，恒填 0，不再做昂贵递归。
    sizeBytes: 0,
    lastModified: jsonFile.lastModifiedSync(),
    isolatedMods: isolated,
  );
}

/// 从 `group:artifact:version` 形式的库坐标里取 version；没有返回空串。
String _versionOf(List<String> names, String prefix) {
  for (final n in names) {
    if (!n.startsWith(prefix)) continue;
    final parts = n.split(':');
    if (parts.length > 2) return parts[2];
  }
  return '';
}

/// 同上，但「没有」时返回 null，便于用 `??` 依次回退多个候选坐标。
String? _versionOfOrNull(List<String> names, String prefix) {
  final v = _versionOf(names, prefix);
  return v.isEmpty ? null : v;
}

String _tailVersion(String id, String marker) {
  final i = id.toLowerCase().indexOf(marker.toLowerCase());
  if (i < 0) return '';
  return id
      .substring(i + marker.length)
      .replaceAll(RegExp(r'^[_\-\s]+'), '')
      .trim();
}

/// 实例的 mods 目录：跟随 [effectiveIsolation] 的结论。
///
/// 默认 auto（同 PCL：可装 Mod 的版本隔离）；自包含整合包包根始终读包根
/// `mods/`，不会误算成空的 `versions/<id>/mods`。
String modsDirFor(String minecraftDir, InstanceInfo inst, {int? isolation}) {
  final sep = Platform.pathSeparator;
  if (effectiveIsolation(minecraftDir, inst, isolation ?? kIsolationAuto)) {
    return '$minecraftDir${sep}versions$sep${inst.id}${sep}mods';
  }
  return '$minecraftDir${sep}mods';
}

/// 当前实例实际生效的 mods 目录。
///
/// 安装外部 Mod、扫描模组列表、收集加载器线索必须统一走这里，首参固定为
/// [InstanceInfo.gameRoot]；自包含整合包的包根不是 `.minecraft`，若传
/// 全局 `.minecraft` 会误落到 `.minecraft/versions/<内部版本号>/mods`。
String instanceModsDir(InstanceInfo inst, {int? isolation}) =>
    modsDirFor(inst.gameRoot, inst, isolation: isolation);

/// 游戏中心「实例资源」下载目标：一律落到该实例真正对应的文件夹。
///
/// 两套落点逻辑的分界线就在调用方：
/// - 游戏中心（downloadScope == 'game'）用本函数，只认真实游戏目录
///   [mcDir] / 实例目录 [instanceDir]，**不读** gameCenterDownloadDir。
///   老配置可能被误填成资源下载根（downloads），一旦参与决策就会出现
///   「下载面板显示已安装，模组页/游戏里却看不到」。
/// - 其他入口用 AppConfig.resourceDownloadRoot()，按系统设置保存。
///
/// - [modsDir] 是模组页实际扫描的目录；非空时 Mod 强制对齐它。
/// - [isolated] 传 shouldIsolateVersion(instance, mode) 的结果，
///   保证资源包/光影/数据包与 Mod 遵从同一套版本隔离策略。
String gameInstanceResourceDir({
  required String mcDir,
  required String instanceDir,
  required bool isolated,
  required String subFolder,
  required String modsDir,
}) {
  if (subFolder == 'mods' && modsDir.trim().isNotEmpty) return modsDir.trim();
  final game = mcDir.trim();
  if (game.isEmpty) return '';
  final sep = Platform.pathSeparator;
  final instance = instanceDir.trim();
  if (isolated && instance.isNotEmpty) return '$instance$sep$subFolder';
  return '$game$sep$subFolder';
}

/// 游戏中心下载某类资源的默认目录：装进该游戏版本目录。
///
/// 与 [modsDirFor] 略有不同——这里只要版本目录存在，就把新资源也放进版本目录
/// （即使该类型子目录尚未创建），符合「游戏中心下载默认在该版本目录下」的预期；
/// 版本目录不存在才回退到游戏根目录。
String resourceDirForId(String minecraftDir, String instanceId, String subdir) {
  if (minecraftDir.isEmpty) return '';
  final sep = Platform.pathSeparator;
  if (instanceId.isEmpty) return '$minecraftDir$sep$subdir';
  final vSub = '$minecraftDir${sep}versions$sep$instanceId$sep$subdir';
  // 用户手填的游戏目录可能指向网络盘/已拔出的移动盘/无权限目录：
  // existsSync 在这些场景下会抛 FileSystemException，不能让它冒到下载流程。
  try {
    if (Directory(vSub).existsSync()) return vSub;
    if (Directory('$minecraftDir${sep}versions$sep$instanceId').existsSync()) {
      return vSub;
    }
  } catch (_) {
    // 探测失败即按游戏根目录回退，不影响下载。
  }
  return '$minecraftDir$sep$subdir';
}

/// 读取/打包已有实例资源时的目录解析：**只按磁盘子目录存在性**判定——
/// `versions/<id>/<subdir>` 真实存在就用版本目录，否则回退 `.minecraft` 根目录。
/// 注意这与 [scanInstances] 的 Mod 统计口径不同：扫描已改为 PCL 五档隔离判定，
/// 本函数刻意保持「存在性」口径以兼容自包含整合包根；也与 PCL 的 PathIndie 口径
/// 不同（PCL 打包与启动共用隔离路径，本函数不随隔离档位变化）。
/// [resourceDirForId] 则是「下载新资源」用的，只要版本目录存在就往版本目录放
/// （即使子目录还没建）。
///
/// 典型误区：自包含整合包的 `versions/<id>/` 必然存在（放 jar/json），但 Mod 实际
/// 装在包根的 `mods/`。若误用 [resourceDirForId]，打包会指向空的 `versions/<id>/mods`。
String resourceDirForPacking(
  String minecraftDir,
  String instanceId,
  String subdir,
) {
  if (minecraftDir.isEmpty) return '';
  final sep = Platform.pathSeparator;
  final global = '$minecraftDir$sep$subdir';
  if (instanceId.isEmpty) return global;
  final vSub = '$minecraftDir${sep}versions$sep$instanceId$sep$subdir';
  try {
    if (Directory(vSub).existsSync()) return vSub;
  } catch (_) {
    // 探测失败按游戏根目录回退，不影响打包。
  }
  return global;
}
