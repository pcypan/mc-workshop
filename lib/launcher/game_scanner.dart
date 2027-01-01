/// 磁盘游戏扫描：递归扫描用户所选文件夹 / 盘符，找出所有 Minecraft 游戏版本。
///
/// 与 [discoverMinecraftDirs] / [discoverPclGameRoots] 的区别：那两个只查
/// 固定候选路径（AppData、各盘 PCL2 目录等），本模块从用户指定的任意起点
/// **递归下钻**，能找到散落在其它目录 / 移动硬盘里的 .minecraft。
///
/// 判定「一个版本存在」的口径与 instance.dart 完全一致：
/// `<root>/versions/<id>/<id>.json` 存在即算一个可识别版本。
/// 解析详细信息复用 [scanInstances]，保证 loader / mcVersion / javaMajor 等
/// 与既有实例列表同源，不重复实现。
///
/// 纯 Dart、可注入（起点路径 / 最大深度 / 跳过目录名），便于单测；
/// UI 侧应把 [scanGameVersions] 放进 isolate，避免整盘扫描卡住主线程。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'instance.dart';

/// 在独立 isolate 里递归扫描游戏版本（顶层包装，避免捕获 State 的 this）。
/// 详见 mod_manager.loadModsInIsolate / java_runtime.findJavaRuntimesInIsolate
/// 的注释：闭包必须写在顶层函数里，否则序列化时会连带捕获不可发送的
/// WidgetsFlutterBinding，运行期报「object is unsendable」。
Future<List<GameScanEntry>> scanGameVersionsInIsolate(
  String start, {
  int isolation = kIsolationAuto,
  List<String> skipRoots = const [],
}) => Isolate.run(
  () => scanGameVersions(start, isolation: isolation, skipRoots: skipRoots),
);

/// 同上：在 isolate 里计算扫描指纹。
Future<String> gameScanSignatureInIsolate(String start) =>
    Isolate.run(() => gameScanSignature(start));

/// 版本库里一条「死记录」的三种状态（体检结果，纯读、不落盘）。
///
/// - [alive]：root 存在，且 `root/versions/<id>/<id>.json` 可解析；
/// - [orphan]：root 存在，但找不到对应实例 json（多半是包改名/重装过）；
/// - [missing]：root 本身不存在（外接盘没插、网络盘掉线也会是这种）。
///
/// 只有 [missing] / [orphan] 会在列表里标灰；绝不自动删记录——后者的
/// root 可能只是暂时不可达，删掉会连带丢失 isStar/displayFolder 等手工信息。
enum EntryHealth { alive, orphan, missing }

/// 体检单条记录。纯 IO，无副作用，可在 isolate 里批量调用。
///
/// 判活口径与扫描器一致：`<root>/versions/<id>/<id>.json`，但比存在性更严——
/// json 损坏/空文件也算 [orphan]，避免列表显示正常、点启动才报错。
EntryHealth probeEntryHealth(GameScanEntry e) {
  final root = e.root.trim();
  final id = e.id.trim();
  if (root.isEmpty || id.isEmpty) return EntryHealth.missing;
  Directory dir;
  try {
    dir = Directory(root);
    if (!dir.existsSync()) return EntryHealth.missing;
  } catch (_) {
    // 网络盘掉线、路径含非法字符等：都按「暂时不可达」处理，不删记录。
    return EntryHealth.missing;
  }
  final sep = Platform.pathSeparator;
  final jsonPath = [root, 'versions', id, '$id.json'].join(sep);
  try {
    final f = File(jsonPath);
    if (!f.existsSync() || f.lengthSync() == 0) return EntryHealth.orphan;
    final decoded = jsonDecode(f.readAsStringSync());
    if (decoded is! Map || !decoded.containsKey('id')) {
      return EntryHealth.orphan; // 文件在但内容损坏/不是版本 json。
    }
    return EntryHealth.alive;
  } catch (_) {
    return EntryHealth.orphan;
  }
}

/// 在 isolate 里批量体检版本库，避免整盘/网络盘的同步 IO 卡住首帧。
///
/// 返回 key → 状态；入参是纯数据列表，可直接跨 isolate 发送。
Future<Map<String, EntryHealth>> probeLibraryHealthInIsolate(
  List<GameScanEntry> entries,
) => Isolate.run(() => {for (final e in entries) e.key: probeEntryHealth(e)});

/// 取路径最后一段文件夹名（兼容 / 与 \ 两种分隔符）。
String lastFolderName(String path) {
  final normalized = path.replaceAll('\\', '/');
  final parts = normalized.split('/').where((p) => p.isNotEmpty).toList();
  return parts.isEmpty ? '' : parts.last;
}

/// 末段是 .minecraft / minecraft（或就是软件安装目录）的，是常规游戏根，
/// 不是整合包子文件夹。
///
/// 直接复用 [isStandardMinecraftRoot]，保证「列表上标共享/隔离」与
/// 「启动时算 game_directory」用的是同一个判定——两套口径分家时，
/// 会出现界面写「共享 N 个模组」、实际却按隔离目录启动的错位。
bool isMinecraftRoot(String path) => isStandardMinecraftRoot(path);

/// 是否是「自包含整合包根」：整包把 .minecraft（常常连启动器）铺在一个
/// 文件夹里，版本管理里按 PCL 的实例口径视为**一个包**。
///
/// 判据只认安装位置 / 包标记 / 「版本目录里还嵌着一层 versions」，
/// **不认**「versions 下有多个目录」——玩家自己的多版本游戏目录同样是
/// 多个 versions，那些是独立实例，合并会凭空少一半。
bool isSelfContainedPackRoot(String root) {
  final t = root.trim();
  if (t.isEmpty || isMinecraftRoot(t)) return false;
  final sep = Platform.pathSeparator;
  // PCL 打包的自包含整合包会带 PCL.ini。
  if (File('$t${sep}PCL.ini').existsSync()) return true;
  final parts = t
      .replaceAll('\\', '/')
      .split('/')
      .where((p) => p.isNotEmpty)
      .toList();
  if (parts.length < 2) return false;
  final parent = parts[parts.length - 2].toLowerCase();
  // 旧布局：<安装目录>/.minecraft/installed/<包名>（1.7.2～1.7.6）。
  if (parent == 'installed') return true;
  // 1.7.7 起：整合包和原版共用一个游戏根，包根落在
  // <.minecraft>/versions/<包名>/，而其内部还有 versions/<id>/<id>.json。
  // 普通版本目录只有 jar+json，不会有这一层，据此区分。
  if (parent != 'versions') return false;
  try {
    final nested = Directory('$t${sep}versions');
    if (!nested.existsSync()) return false;
    for (final e in nested.listSync()) {
      if (e is! Directory) continue;
      final id = e.path.split(sep).last;
      if (File('${e.path}$sep$id.json').existsSync()) return true;
    }
  } catch (_) {
    // 单个目录读不到时按普通版本目录处理，避免误合并。
  }
  return false;
}

/// 版本管理列表的一行：要么是整合包分组标题，要么是一个具体版本条目。
sealed class LibraryRow {
  const LibraryRow();
}

/// 整合包分组标题：同一个包解出来的多个版本都挂在它下面。
class PackGroupRow extends LibraryRow {
  final String pack;
  final int count;
  const PackGroupRow(this.pack, this.count);
}

/// 一个版本条目。
class EntryRow extends LibraryRow {
  final GameScanEntry entry;
  const EntryRow(this.entry);
}

/// 把平铺的版本条目录成「整合包分组 + 包内版本」的行序列。
///
/// 自包含整合包是「一棵游戏根里带 N 个版本」，按 PCL 口径每个版本各占一行；
/// 平铺展示时看起来就像同一个包被装了好几遍。这里把同一个 [packLabel] 的
/// 条目收拢到一条 [PackGroupRow] 下面，非包条目保持原有顺序。
List<LibraryRow> groupLibraryRows(Iterable<GameScanEntry> entries) {
  final list = entries.toList();
  final out = <LibraryRow>[];
  final seen = <String>{};
  for (final e in list) {
    final pack = e.packLabel;
    if (pack.isEmpty) {
      out.add(EntryRow(e));
      continue;
    }
    if (!seen.add(pack)) continue;
    final members = list.where((x) => x.packLabel == pack).toList();
    // 单版本的包不套标题：那一条本身就是「一个包一行」，多一层标题
    // 在不再折叠的侧栏里只是白占一行。
    if (members.length > 1) out.add(PackGroupRow(pack, members.length));
    out.addAll(members.map(EntryRow.new));
  }
  return out;
}

/// 按「先看加载器版、没有再退回原版」过滤：同一个整合包里只要存在
/// 带加载器的版本（Forge / NeoForge / Fabric / Quilt），就把原版底包
/// （`1.20.1` 这种纯版本号）藏起来。
///
/// 依据：原版底包不是给玩家点的——它没有加载器，装了 300 个 Mod 也进不去；
/// 列在加载器版旁边只会让人点错、然后得到一个「缺加载器」的启动失败。
///
/// 只藏明确判成 `vanilla` 的条目：`unknown`（json 损坏）保留，
/// 否则坏实例会静默消失，玩家反而看不到问题。
List<GameScanEntry> preferLoaderVersions(Iterable<GameScanEntry> entries) {
  final list = entries.toList();
  final withLoader = <String>{};
  for (final e in list) {
    final pack = e.packLabel;
    if (pack.isEmpty) continue;
    if (!isVanillaLoaderName(e.loader)) withLoader.add(pack);
  }
  if (withLoader.isEmpty) return list;
  return list
      .where(
        (e) =>
            e.packLabel.isEmpty ||
            !withLoader.contains(e.packLabel) ||
            !isVanillaLoaderName(e.loader),
      )
      .toList();
}

/// 加载器名是否等价于「原版」（空 / vanilla / 纯版本号写法）。
bool isVanillaLoaderName(String loader) {
  final l = loader.trim().toLowerCase();
  return l.isEmpty || l == 'vanilla' || l == '原版';
}

/// 把「一个整合包里的多个版本」折叠成一条实例行。
///
/// 玩家口径：整合包就是「一个游戏」，装完在版本管理里只该看到一行，
/// 包名按整合清单（`packLabel`）显示；包内那堆原版底包 / 加载器版是
/// 启动定位要用的内部版本，不该各占一行把列表撑爆。
///
/// 代表版本的选择（与 [_ensureSelectedHasLoader] 同口径）：
/// 1. 有加载器的版本优先于原版底包——底包没加载器，点进去 300 个 Mod 全失效；
/// 2. 同类里优先可启动的，再优先模组数多的，最后取 id 字典序大的（较新）；
/// 3. 被用户隐藏 / 不可启动的条目不当代表，除非包里只有它。
///
/// 非整合包（[GameScanEntry.packLabel] 为空）原样保留——它们是玩家自己的
/// 多版本目录，各版本是独立实例，绝不合并。
///
/// 纯函数、不改入参，便于单测。返回的条目用 [GameScanEntry.copyWith] 把
/// 代表版本的 `displayFolder` 覆盖成清单包名、`displayName` 覆盖成包名，
/// 这样标题走 [GameScanEntry.title] 时显示的是包名而不是内部 id。
List<GameScanEntry> collapsePackInstances(Iterable<GameScanEntry> entries) {
  final packs = <String, List<GameScanEntry>>{};
  final out = <GameScanEntry>[];
  for (final e in entries) {
    final pack = e.packLabel;
    if (pack.isEmpty) {
      out.add(e);
      continue;
    }
    (packs[pack] ??= <GameScanEntry>[]).add(e);
  }
  for (final members in packs.values) {
    out.add(_packRepresentative(members));
  }
  return out;
}

/// 从同包版本里挑代表，并把显示名换成包名。
GameScanEntry _packRepresentative(List<GameScanEntry> members) {
  if (members.length == 1) return _withPackTitle(members.first);
  // 候选优先级：可显示（未隐藏）、可启动、带加载器、模组多、id 新。
  // 逐层比较而不是加权打分——任何一层有更优者都不看下一层。
  int rank(GameScanEntry e) {
    if (e.hidden) return 0;
    var r = 1;
    if (e.launchable) r += 8;
    if (!isVanillaLoaderName(e.loader)) r += 4;
    if (e.modsCount > 0) r += 2;
    return r;
  }

  var best = members.first;
  var bestRank = rank(best);
  for (final e in members.skip(1)) {
    final r = rank(e);
    if (r > bestRank || (r == bestRank && e.id.compareTo(best.id) > 0)) {
      best = e;
      bestRank = r;
    }
  }
  return _withPackTitle(best);
}

/// 把条目的包名刷新成清单 name（清单存在且与文件夹名不同时）。
/// [GameScanEntry.title] 已优先显示 displayFolder，这里覆盖它即可。
GameScanEntry _withPackTitle(GameScanEntry e) {
  final packName = packDisplayNameForRoot(e.root);
  if (packName.isEmpty || packName == e.displayFolder) return e;
  return e.copyWith(displayFolder: packName);
}

/// 按「已展开的整合包」过滤行序列，供侧栏折叠展示。
///
/// 1.7.32 起不再折叠：多版本的包照样保留一条 [PackGroupRow] 作为分组标签，
/// 但包内版本紧接着全部列出——侧栏本来就窄，折叠后每次都要多点一下，
/// 而玩家真正需要的是「进包就有东西可点」。
List<LibraryRow> visibleLibraryRows(List<LibraryRow> rows) {
  final out = <LibraryRow>[];
  for (final row in rows) {
    out.add(row);
  }
  return out;
}

/// 游戏根对应的「实例展示目录名」。
///
/// 常规 `.minecraft` 根返回空：版本文件夹名已经够区分。
/// 自包含整合包根返回包文件夹名——包根里版本的 id 只是包内 MC 版本号
/// （`1.20.1`），不记包名就会和原版目录里的同名版本撞成两行一样的标题。
/// 其它自定义目录同样留空，各版本用自己的文件夹名，互不覆盖。
String displayFolderForRoot(String root) =>
    isSelfContainedPackRoot(root) ? lastFolderName(root) : '';

/// 整合包在版本管理里显示的包名：优先取包根清单 `.mcworkshop-pack.json`
/// 的 `name`（安装时写入，玩家改过文件夹名也不会跟清单对不上）；
/// 老安装 / 手工复制的包根没有清单时退回包文件夹名。
///
/// 纯读、失败静默——显示层会频繁调用（每帧构建列表），不能因读文件失败抛错。
String packDisplayNameForRoot(String root) {
  final t = root.trim();
  if (t.isEmpty) return '';
  final sep = Platform.pathSeparator;
  try {
    final f = File('$t$sep.mcworkshop-pack.json');
    if (f.existsSync()) {
      final m = jsonDecode(f.readAsStringSync());
      if (m is Map) {
        final name = '${m['name'] ?? ''}'.trim();
        if (name.isNotEmpty) return name;
      }
    }
  } catch (_) {
    // 清单损坏 / 读不到：退回文件夹名。
  }
  return lastFolderName(t);
}

/// 纯原版版本号形态（1.21.1 / 26.1.1 等）：自包含整合包的 id。
/// 带字母后缀的（1.20.1-forge / 1.21.1-NeoForge_x）是加载器版本名，不算。
bool _looksLikeVanillaId(String id) =>
    RegExp(r'^\d+\.\d+(\.\d+)?$').hasMatch(id.trim());

/// 扫描到的一个游戏版本（扁平的一行）。
class GameScanEntry {
  /// 稳定唯一键：`<.minecraft 根>|<版本 id>`，大小写归一，用于去重与持久化。
  final String key;

  /// 版本所属 `.minecraft` 根目录（绝对路径）。
  final String root;

  final String id;

  /// 实例名：版本文件夹名（PCL 口径），自包含整合包由 [displayFolder] 覆盖。
  /// 老配置里可能存着「NeoForge 20.4 · 1.20.4」这种旧格式，展示请走 [title]。
  final String displayName;

  /// 版本管理主标题的自定义显示名。
  ///
  /// 自包含整合包安装到 `<安装根>/<包名>/` 后，[id] 是被依赖的 MC 版本号
  /// （启动定位要用 `versions/<id>/`，不能改），用户想看到的其实是包名文件夹。
  /// 该字段非空时 [versionFolderName] 优先显示它；普通版本留空即可。
  final String displayFolder;
  final String mcVersion;
  final String loader;
  final int modsCount;

  /// 模组数是从哪数出来的：true = 该版本自己的 `versions/<id>/mods`
  /// （版本隔离），false = `.minecraft/mods`（全版本共享）。
  /// 列表里据此标「隔离 / 共享」，否则多个版本显示同一个数字会让人以为隔离失效。
  final bool isolated;
  final bool launchable;

  /// 用户收藏标记（版本管理里置顶分组）。老配置无此键时默认 false。
  final bool isStar;

  /// PCL 同款隐藏标记：版本目录里有 `.pclignore` 即为隐藏。
  /// 隐藏项默认不出现在列表，只在「隐藏」分组里可见。
  final bool hidden;

  const GameScanEntry({
    required this.key,
    required this.root,
    required this.id,
    required this.displayName,
    required this.mcVersion,
    required this.loader,
    required this.modsCount,
    required this.launchable,
    this.isolated = false,
    this.displayFolder = '',
    this.isStar = false,
    this.hidden = false,
  });

  /// 列表与日志统一使用的实例名。
  ///
  /// 自包含整合包（[displayFolder] 非空）：显示包名——这才是玩家认的那个
  /// 「游戏」，包内版本 id 只是启动定位用的内部版本号。
  /// 普通版本：显示版本文件夹名（PCL 的实例边界 `versions/<id>`），这也是
  /// `displayFolder` 留空时的回退。
  ///
  /// 不要用「加载器 + MC 版本」拼名字：同一套 Forge 1.20.1 装两份会重名。
  String get title {
    final pack = displayFolder.trim();
    if (pack.isNotEmpty) return pack;
    final v = id.trim();
    if (v.isNotEmpty) return v;
    return displayName.trim();
  }

  /// 所属整合包名：只有自包含整合包根才非空。
  ///
  /// 包内的版本各自占一行（与 PCL 一致），靠这个标签告诉玩家
  /// 「这两行是同一个包解压出来的」，而不是重复条目。
  String get packLabel => displayFolder.trim();

  /// 派生一个新实例，只改指定字段（收藏 / 显示名 / 隐藏 / 扫描刷新用）。
  GameScanEntry copyWith({
    bool? isStar,
    String? displayFolder,
    bool? hidden,
    int? modsCount,
    bool? launchable,
    bool? isolated,
    String? loader,
    String? mcVersion,
    String? displayName,
  }) => GameScanEntry(
    key: key,
    root: root,
    id: id,
    displayName: displayName ?? this.displayName,
    mcVersion: mcVersion ?? this.mcVersion,
    loader: loader ?? this.loader,
    modsCount: modsCount ?? this.modsCount,
    launchable: launchable ?? this.launchable,
    isolated: isolated ?? this.isolated,
    displayFolder: displayFolder ?? this.displayFolder,
    isStar: isStar ?? this.isStar,
    hidden: hidden ?? this.hidden,
  );

  Map<String, dynamic> toJson() => {
    'key': key,
    'root': root,
    'id': id,
    'displayName': displayName,
    'displayFolder': displayFolder,
    'mcVersion': mcVersion,
    'loader': loader,
    'modsCount': modsCount,
    'launchable': launchable,
    'isolated': isolated,
    'isStar': isStar,
    'hidden': hidden,
  };

  factory GameScanEntry.fromJson(Map<String, dynamic> j) {
    final root = (j['root'] as String?) ?? '';
    final id = (j['id'] as String?) ?? '';
    final saved = (j['displayFolder'] as String?) ?? '';
    // 兼容老数据：老版本没存 displayFolder 键，靠目录特征推断整合包名；
    // 新数据总会写这个键（空串 = 就是版本名），否则「原版装到安装目录」
    // 这类非 .minecraft 的根会被误当成整合包，标题变成安装目录名。
    final inferred = j.containsKey('displayFolder')
        ? saved
        : (_looksLikeVanillaId(id) && !isMinecraftRoot(root))
        ? lastFolderName(root)
        : '';
    return GameScanEntry(
      key: (j['key'] as String?) ?? '',
      root: root,
      id: id,
      displayName: (j['displayName'] as String?) ?? '',
      displayFolder: inferred,
      mcVersion: (j['mcVersion'] as String?) ?? '',
      loader: (j['loader'] as String?) ?? '',
      modsCount: (j['modsCount'] as num?)?.toInt() ?? 0,
      launchable: (j['launchable'] as bool?) ?? false,
      // 老配置没有这个键：按磁盘事实补——版本目录自带 mods 就是隔离，
      // 否则是共享根 mods。新配置直接用扫描时按隔离模式算好的值。
      isolated: j.containsKey('isolated')
          ? ((j['isolated'] as bool?) ?? false)
          : _probeIsolated(root, id),
      isStar: (j['isStar'] as bool?) ?? false,
      hidden: (j['hidden'] as bool?) ?? false,
    );
  }

  @override
  String toString() => '$displayName ($root)';
}

/// 老配置缺 isolated 键时的兜底：`versions/<id>/mods` 存在即视为隔离。
/// 只做一次 existsSync，列表十来条，开销可忽略。
bool _probeIsolated(String root, String id) {
  if (root.isEmpty || id.isEmpty) return false;
  final sep = Platform.pathSeparator;
  try {
    return Directory('$root${sep}versions$sep$id${sep}mods').existsSync();
  } catch (_) {
    return false;
  }
}

/// 版本管理分组（对齐 PCL 的卡片分类）。
enum VersionCategory { star, api, vanilla, snapshot, fool, error, hidden }

/// 愚人节版本的 id 特征（PCL GetMcFoolName 的同口径简化版）。
const _foolTokens = <String>['20w14', '1.14_combat', '3d shareware', 'april'];

/// 判断 MC 版本号是否为快照 / 预览版。
/// 用 PCL 同款的格式特征，避免把普通版本 id 里的字母（如 `new`）误判。
final _snapshotPattern = RegExp(
  r'(^\d{2}w\d{2}[a-z]?$|pre\d+$|rc\d+$|[-_]snapshot|experimental)',
  caseSensitive: false,
);

bool _isSnapshotId(String id) => _snapshotPattern.hasMatch(id.trim());

/// 版本条目归属的分组。优先级与 PCL 一致：隐藏 > 错误 > 收藏 > 加载器 >
/// 原版 > 快照 > 愚人节。
VersionCategory categoryOf(GameScanEntry e) {
  if (e.hidden) return VersionCategory.hidden;
  if (!e.launchable) return VersionCategory.error;
  if (e.isStar) return VersionCategory.star;
  final v = e.id.toLowerCase();
  if (v == '2.0' || _foolTokens.any((t) => v.contains(t))) {
    return VersionCategory.fool;
  }
  final l = e.loader.toLowerCase();
  if (l.isNotEmpty && l != 'vanilla') return VersionCategory.api;
  if (_isSnapshotId(e.mcVersion) || _isSnapshotId(e.id)) {
    return VersionCategory.snapshot;
  }
  return VersionCategory.vanilla;
}

/// 分组在列表里的先后顺序（数字小的在前）。
int categoryRank(VersionCategory c) => switch (c) {
  VersionCategory.star => 0,
  VersionCategory.api => 1,
  VersionCategory.vanilla => 2,
  VersionCategory.snapshot => 3,
  VersionCategory.fool => 4,
  VersionCategory.error => 5,
  VersionCategory.hidden => 6,
};

List<int> _versionNumbers(String v) =>
    RegExp(r'\d+')
        .allMatches(v)
        .map((m) => int.tryParse(m.group(0) ?? '') ?? 0)
        .toList();

int _compareMcVersion(String a, String b) {
  final na = _versionNumbers(a);
  final nb = _versionNumbers(b);
  for (var i = 0; i < na.length && i < nb.length; i++) {
    if (na[i] != nb[i]) return na[i].compareTo(nb[i]);
  }
  if (na.length != nb.length) return na.length.compareTo(nb.length);
  return a.toLowerCase().compareTo(b.toLowerCase());
}

/// 分组优先、组内按 MC 版本号降序排列的版本列表。
List<GameScanEntry> sortGameLibrary(Iterable<GameScanEntry> entries) {
  final out = entries.toList();
  out.sort((a, b) {
    final g = categoryRank(categoryOf(a))
        .compareTo(categoryRank(categoryOf(b)));
    if (g != 0) return g;
    final v = _compareMcVersion(b.mcVersion, a.mcVersion);
    if (v != 0) return v;
    return a.id.toLowerCase().compareTo(b.id.toLowerCase());
  });
  return out;
}

/// 某个扫描条目对应的版本目录：`<root>/versions/<id>`。
/// 「打开文件夹」「删除磁盘」都作用在这一层，不误伤整个 .minecraft 根。
String versionDirOf(GameScanEntry e) {
  final sep = Platform.pathSeparator;
  return '${e.root}${sep}versions$sep${e.id}';
}

/// 版本管理里「删除」一行时要删的磁盘目标与要清掉的列表记录。
///
/// 侧栏把自包含整合包折叠成一行，所以删这一行必须一步删掉整个包根并清掉
/// 包内所有版本记录；若只删代表版本的 `<包根>/versions/<id>`，另一个版本
/// 会立刻顶上来，玩家看到的是「删了一次没成功，要删两次」。
class VersionDeleteScope {
  const VersionDeleteScope({
    required this.wholePack,
    required this.target,
    required this.affected,
  });

  /// 是否删除整个自包含整合包根（而不只是单个 `versions/<id>`）。
  final bool wholePack;

  /// 实际要移到回收站的磁盘目录。
  final String target;

  /// 需要从版本库列表/健康缓存里一起清掉的记录。
  final List<GameScanEntry> affected;
}

VersionDeleteScope deleteScopeForEntry(
  GameScanEntry e,
  Iterable<GameScanEntry> library,
) {
  if (!isSelfContainedPackRoot(e.root)) {
    return VersionDeleteScope(
      wholePack: false,
      target: versionDirOf(e),
      affected: [e],
    );
  }
  final affected = library.where((x) => sameGameRoot(x.root, e.root)).toList();
  if (!affected.any((x) => x.key == e.key)) affected.add(e);
  return VersionDeleteScope(
    wholePack: true,
    target: e.root,
    affected: affected,
  );
}

/// PCL 同款隐藏标记文件：版本目录下放 `.pclignore` 即从普通列表隐藏。
String pclIgnorePathOf(GameScanEntry e) =>
    '${versionDirOf(e)}${Platform.pathSeparator}.pclignore';

/// 默认跳过的目录名（大小写不敏感）：系统目录、依赖缓存、版本控制等。
/// 整盘扫描时这些目录既不可能藏游戏，又会拖慢速度。
const Set<String> kDefaultSkipDirNames = {
  'windows',
  'program files',
  'program files (x86)',
  'programdata',
  r'$recycle.bin',
  'system volume information',
  'node_modules',
  '.git',
  '.svn',
  '.idea',
  '.vscode',
  'appdata', // 官方 .minecraft 会由固定候选探测覆盖；整盘递归不深入用户AppData。
  'temp',
  'tmp',
  'cache',
};

/// 游戏条目的稳定唯一键：`<.minecraft 根>|<版本 id>`，大小写与斜杠归一。
/// UI 用它判断某一行是否为当前选中实例。
String gameKey(String root, String id) =>
    '${root.replaceAll('\\', '/').toLowerCase()}|${id.toLowerCase()}';

/// 两个游戏根是否指向同一个目录。
///
/// Windows 路径大小写与分隔符都不敏感；版本库合并、包级删除等地方必须
/// 用这个比较，直接比字符串会把同一包的两条记录当成两个包。
bool sameGameRoot(String a, String b) {
  String norm(String s) {
    var t = s.trim().replaceAll('\\', '/').toLowerCase();
    // 去掉路径末尾的分隔符，但保留盘符根 `c:/` 本身。
    while (t.length > 3 && t.endsWith('/')) {
      t = t.substring(0, t.length - 1);
    }
    return t;
  }

  return norm(a) == norm(b);
}

/// 按侧栏折叠口径统计「有失效版本的实例」数。
///
/// 自包含整合包在列表里只占一行：同一个包根下无论坏了几条版本记录，都只
/// 算一个实例有问题。这样提示条的数字与玩家能点到的行才对得上。
int countAffectedInstances(
  Iterable<GameScanEntry> library,
  Set<String> deadKeys,
) {
  final packRoots = <String>{};
  var loose = 0;
  for (final e in library) {
    if (!deadKeys.contains(e.key)) continue;
    if (isSelfContainedPackRoot(e.root)) {
      packRoots.add(e.root.replaceAll('\\', '/').toLowerCase());
    } else {
      loose++;
    }
  }
  return packRoots.length + loose;
}

/// 失效记录里属于整合包内部、折叠后根本看不到的条数。
/// 提示条用它解释「为什么列表看着正常却还报异常」。
int countDeadInsidePacks(
  Iterable<GameScanEntry> library,
  Set<String> deadKeys,
) =>
    library
        .where((e) =>
            deadKeys.contains(e.key) && isSelfContainedPackRoot(e.root))
        .length;

/// 判断 [dir] 是否是一个 Minecraft 游戏根：其 versions/ 下至少有一个
/// `<id>/<id>.json`（与 instance.dart 口径一致），或根下有 launcher_profiles.json。
bool _looksLikeGameRoot(String dir, String sep) {
  try {
    final versions = Directory('$dir${sep}versions');
    if (versions.existsSync()) {
      for (final e in versions.listSync()) {
        if (e is! Directory) continue;
        final name = e.path.split(sep).last;
        if (File('${e.path}$sep$name.json').existsSync()) return true;
      }
    }
    // 定点探测标志文件即可：此前对每个候选目录 listSync() 全量列举，
    // 整盘扫描时这是最贵的一笔 I/O。Windows 文件系统大小写不敏感，
    // existsSync 对 Launcher_Profiles.json 等变体同样命中。
    if (File('$dir${sep}launcher_profiles.json').existsSync()) return true;
    return false;
  } catch (_) {
    return false;
  }
}

/// 从单个游戏根读取全部版本，转成扁平扫描条目。
///
/// [isolation] 与 [scanInstances] 同口径：决定模组数读版本目录还是共享目录，
/// 同时把结果写进 [GameScanEntry.isolated] 供列表标注。
List<GameScanEntry> _entriesFromRoot(
  String root, {
  int isolation = kIsolationAuto,
}) {
  final all = scanInstances(root, isolation: isolation);
  if (all.isEmpty) return const [];
  // PCL 的实例边界：`versions/<id>` 一个目录一个实例，任何游戏根都一样。
  // 自包含整合包根里同时有原版底包和加载器版时，它们是两个真实版本，
  // 各占一行（标题是各自的文件夹名）；包名走 [GameScanEntry.packLabel]。
  final folder = displayFolderForRoot(root);
  final out = <GameScanEntry>[];
  for (final inst in all) {
    // 实例可能不在本次扫描的根上：`<根>/versions/<包名>/versions/<id>` 这种
    // 自包含包根里的版本，真正归属是包根，key/root 都要按包根记，
    // 否则同一个版本会在列表里出现两份（父根一份、包根一份）。
    final owner = inst.gameRoot.trim().isEmpty ? root : inst.gameRoot;
    out.add(
      GameScanEntry(
        key: gameKey(owner, inst.id),
        root: owner,
        id: inst.id,
        displayName: inst.displayName,
        displayFolder: owner == root ? folder : displayFolderForRoot(owner),
        mcVersion: inst.mcVersion,
        loader: inst.loader,
        modsCount: inst.modsEnabled,
        isolated: inst.isolatedMods,
        launchable: inst.launchable,
        hidden: File(
          '$owner${Platform.pathSeparator}versions${Platform.pathSeparator}'
          '${inst.id}${Platform.pathSeparator}.pclignore',
        ).existsSync(),
      ),
    );
  }
  return out;
}

/// 计算某个游戏根的「目录指纹」：只列 versions/ 下的目录名 + 各版本目录的
/// 最后修改时间，不解析任何 json/模组。借鉴 PCL2 的 VersionCache 思路——
/// 指纹一致就说明版本文件夹没变化，可以直接复用上次扫描结果，省去重扫。
///
/// 纯 Dart，返回空串表示目录不存在/无版本。放 isolate 里调用避免卡 UI。
String gameRootFingerprint(String root) {
  try {
    final sep = Platform.pathSeparator;
    final versions = Directory('$root${sep}versions');
    if (!versions.existsSync()) return '';
    final ids = <String>[];
    for (final e in versions.listSync()) {
      if (e is! Directory) continue;
      final id = e.path.split(sep).last;
      // 目录名 + 最后修改毫秒，既是身份也是「内容变动」的近似信号。
      // 新增/删除版本会改变目录名集合；改 json/加模组会更新目录 mtime。
      ids.add('$id@${e.statSync().modified.millisecondsSinceEpoch}');
    }
    if (ids.isEmpty) return '';
    ids.sort();
    return ids.join('|');
  } catch (_) {
    return '';
  }
}

/// 标准游戏根的 `versions/` 下若还嵌着自包含整合包包根
/// （`versions/<包名>/versions/<id>/<id>.json`），把这些包根一并找出来。
///
/// 1.7.7 起整合包和原版共用一个 `.minecraft`，而 [findGameRoots] 命中
/// `.minecraft` 后就停止下钻；不补这一层的话，装好的整合包在版本管理里
/// 会整个消失。普通版本目录没有内层 versions，不会被误算成包根。
List<String> _nestedPackRoots(String gameRoot) {
  if (!isStandardMinecraftRoot(gameRoot)) return const [];
  final sep = Platform.pathSeparator;
  try {
    final versions = Directory('$gameRoot${sep}versions');
    if (!versions.existsSync()) return const [];
    final out = <String>[];
    for (final e in versions.listSync()) {
      if (e is! Directory) continue;
      if (isSelfContainedPackRoot(e.path)) out.add(e.path);
    }
    return out;
  } catch (_) {
    return const [];
  }
}

/// 递归找出 [start] 下所有 Minecraft 游戏根（命中即停，不深入版本目录）。
/// 扫描与指纹共用同一套遍历口径，保证两者看到的游戏根一致。
List<String> findGameRoots(
  String start, {
  int maxDepth = 5,
  Set<String>? skipDirNames,
}) {
  final root = start.trim();
  if (root.isEmpty) return const [];
  final startDir = Directory(root);
  if (!startDir.existsSync()) return const [];
  final sep = Platform.pathSeparator;
  final skip = skipDirNames ?? kDefaultSkipDirNames;
  final roots = <String>[];

  void visit(String dir, int depth) {
    if (depth > maxDepth) return;
    try {
      if (_looksLikeGameRoot(dir, sep)) {
        roots.add(dir);
        // 命中即停，但 versions 里嵌着的整合包包根要单独补进来（见
        // [_nestedPackRoots]），否则共用一个 .minecraft 时整包会被漏掉。
        roots.addAll(_nestedPackRoots(dir));
        return;
      }
      if (depth == maxDepth) return;
      for (final e in Directory(dir).listSync(followLinks: false)) {
        if (e is! Directory) continue;
        final name = e.path.split(sep).last;
        if (skip.contains(name.toLowerCase())) continue;
        visit(e.path, depth + 1);
      }
    } catch (_) {
      // 单个目录权限/IO 异常不影响整体。
    }
  }

  visit(startDir.path, 0);
  return roots.toSet().toList();
}

/// 对扫描起点做整体指纹：递归找到所有游戏根，再拼每个根的目录指纹。
/// 比逐版本解析 json 轻得多——指纹一致即可复用上次扫描结果。
/// [maxDepth]/[skipDirNames] 需与实际扫描时一致。
String gameScanSignature(
  String start, {
  int maxDepth = 5,
  Set<String>? skipDirNames,
}) {
  final roots = findGameRoots(
    start,
    maxDepth: maxDepth,
    skipDirNames: skipDirNames,
  );
  final parts = <String>[];
  for (final r in roots) {
    final fp = gameRootFingerprint(r);
    if (fp.isNotEmpty) parts.add('${r.toLowerCase()}=$fp');
  }
  if (parts.isEmpty) return '';
  parts.sort();
  return parts.join(';');
}

/// 递归扫描 [start] 下所有 Minecraft 游戏版本。
///
/// [maxDepth] 限制递归层数（默认 5，整盘扫描也不至于失控）；
/// [skipDirNames] 是要跳过的目录名集合，传空集合可关闭跳过（测试用）。
///
/// 命中一个游戏根后**不再深入它的子目录**（版本目录里不会再套 .minecraft），
/// 避免重复与无谓遍历。结果按 key 去重、按 root 再 id 排序。
List<GameScanEntry> scanGameVersions(
  String start, {
  int maxDepth = 5,
  Set<String>? skipDirNames,
  int isolation = kIsolationAuto,
  List<String> skipRoots = const [],
}) {
  final found = <String, GameScanEntry>{};
  // 这些目录是软件自己的运行/临时目录（`modpack_work` 解包中间态），
  // 扫进来会和 `installed` 里已装好的同一个包重复，而且临时目录随时会被
  // 清掉，列表里留下的是死条目。
  final skip = skipRoots
      .map((p) => p.replaceAll('\\', '/').toLowerCase())
      .where((p) => p.isNotEmpty)
      .toList();
  bool isSkipped(String root) {
    final n = root.replaceAll('\\', '/').toLowerCase();
    for (final p in skip) {
      if (n == p || n.startsWith('$p/')) return true;
    }
    return false;
  }

  for (final gameRoot in findGameRoots(
    start,
    maxDepth: maxDepth,
    skipDirNames: skipDirNames,
  )) {
    if (isSkipped(gameRoot)) continue;
    for (final e in _entriesFromRoot(gameRoot, isolation: isolation)) {
      found.putIfAbsent(e.key, () => e);
    }
  }

  final out = found.values.toList()
    ..sort((a, b) {
      final c = a.root.toLowerCase().compareTo(b.root.toLowerCase());
      if (c != 0) return c;
      return a.id.toLowerCase().compareTo(b.id.toLowerCase());
    });
  return out;
}
