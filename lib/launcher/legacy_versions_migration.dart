/// 旧版布局迁移：把 `<安装目录>\versions`、`<安装目录>\installed` 以及
/// `<安装目录>\.minecraft\installed` 里的内容，统一搬进
/// `<安装目录>\.minecraft\versions`。
///
/// 背景：v1.7.2 之前原版下载默认装到「安装目录/versions」、整合包装到
/// 「安装目录/installed」；1.7.3～1.7.6 把游戏根统一到 `.minecraft`，但
/// 整合包单独放在 `.minecraft/installed`。1.7.7 起按 PCL 语义只保留一个
/// versions：原版和整合包都在这里，按实例名隔离。放着不管会出现两套目录：
/// 启动器只认新的那套，旧整合包在界面上「消失」，但磁盘还占着几个 G。
///
/// 处理原则：
/// - **只在同一卷内 rename**（两个路径本来就在安装目录下），瞬时完成、不复制；
/// - 目标已有同名版本时**跳过**，绝不覆盖玩家现成的实例；
/// - 任何一个版本失败只影响它自己，其余照常搬；源目录残留不动，不删除数据；
/// - 全部搬空后删除空的 `versions` 壳目录（非递归，失败也无所谓）。
library;

import 'dart:io';

import '../core/app_config.dart';
import 'game_scanner.dart';
import 'instance.dart';
import 'launcher_store.dart';
import 'modpack_registry.dart';

/// 迁移结果。`error` 只放第一条异常文本，供日志提示。
typedef LegacyVersionsResult = ({
  int moved,
  int skipped,
  int failed,
  String error,
});

/// 把 [installDir]/versions 下的版本并入 [newRoot]/versions。
///
/// [installDir] 一般是 exe 所在目录，[newRoot] 是 `<安装目录>/.minecraft`。
/// 两者相同或源目录不存在时直接返回全 0。
LegacyVersionsResult migrateLegacyVersionsDir({
  required String installDir,
  required String newRoot,
}) => _mergeSubdirs(installDir: installDir, newRoot: newRoot, sub: 'versions');

/// 把 [installDir]/installed 下的整合包根并入 [newRoot]/versions。
///
/// PCL 只有一个游戏根：整合包解压进去后 `versions` / `mods` 都在 `.minecraft`
/// 里，不存在「安装目录旁边单独放一批包」这种布局。1.7.3 之前的整合包装到
/// `<安装目录>/installed/<包名>`（包根自带 versions、mods）；这里整包搬到
/// `<.minecraft>/versions/<包名>`，包根结构不动——自包含整合包靠包根里的
/// versions 启动，拆开就会坏。
LegacyVersionsResult migrateLegacyInstalledDir({
  required String installDir,
  required String newRoot,
}) => _mergeSubdirs(
  installDir: installDir,
  newRoot: newRoot,
  sub: 'installed',
  targetSub: 'versions',
);

/// 把 1.7.3～1.7.6 的 `<.minecraft>/installed/<包名>` 并进
/// `<.minecraft>/versions/<包名>`。
///
/// 源和目标都在同一个游戏根下，[root] 既是 installDir 也是 newRoot；
/// [_mergeSubdirs] 的「同源同目标」短路只在子目录名相同时触发，这里源是
/// installed、目标是 versions，因此可以正常搬运。
LegacyVersionsResult migrateRootInstalledDir({required String root}) =>
    _mergeSubdirs(
      installDir: root,
      newRoot: root,
      sub: 'installed',
      targetSub: 'versions',
    );

/// 通用实现：把 `<installDir>/<sub>` 的每个条目 rename 到 `<newRoot>/<targetSub>`。
LegacyVersionsResult _mergeSubdirs({
  required String installDir,
  required String newRoot,
  required String sub,
  String? targetSub,
}) {
  const none = (moved: 0, skipped: 0, failed: 0, error: '');
  final sep = Platform.pathSeparator;
  final dstSub = targetSub ?? sub;
  final install = installDir.trim();
  final root = newRoot.trim();
  if (install.isEmpty || root.isEmpty) return none;
  if (_norm(install) == _norm(root) && sub == dstSub) return none;

  final legacy = Directory('$install$sep$sub');
  if (!legacy.existsSync()) return none;

  List<FileSystemEntity> entries;
  try {
    entries = legacy.listSync();
  } catch (e) {
    return (moved: 0, skipped: 0, failed: 0, error: '$e');
  }
  if (entries.isEmpty) return none;

  final target = Directory('$root$sep$dstSub');
  try {
    target.createSync(recursive: true);
  } catch (e) {
    return (moved: 0, skipped: 0, failed: entries.length, error: '$e');
  }

  var moved = 0;
  var skipped = 0;
  var failed = 0;
  var error = '';

  for (final e in entries) {
    final name = _lastSegment(e.path);
    if (name.isEmpty) continue;
    final destPath = '${target.path}$sep$name';
    if (FileSystemEntity.typeSync(destPath) != FileSystemEntityType.notFound) {
      // 目标已有同名条目：保留右边（玩家现役的那份），源留着让用户自己处理。
      skipped++;
      continue;
    }
    try {
      if (e is Directory || e is File) {
        _renameWithRetry(e, destPath);
        moved++;
      } else {
        continue;
      }
    } catch (err) {
      failed++;
      if (error.isEmpty) error = '$err';
    }
  }

  // 只有确认搬空了才删壳：目录里还有东西（被跳过/失败）就原样保留。
  if (moved > 0) {
    try {
      if (legacy.existsSync() && legacy.listSync().isEmpty) {
        legacy.deleteSync();
      }
    } catch (_) {
      // 壳删不掉不影响任何功能。
    }
  }
  return (moved: moved, skipped: skipped, failed: failed, error: error);
}

/// 重命名单个条目；Windows 上目标刚好被杀软、搜索索引器或资源管理器
/// 短暂占用时 `rename` 会抛 [FileSystemException]（errno 5/32/183），
/// 退避几十毫秒再试通常就能成功。
///
/// 迁移本身是「搬不动就留到下次启动再试」的语义，这里加一档短重试只是让
/// 绝大多数瞬态占用一次搬完，避免玩家的整合包晚一次启动才出现在版本管理里。
void _renameWithRetry(FileSystemEntity entity, String destPath) {
  const delaysMs = [20, 60, 120];
  for (var attempt = 0; ; attempt++) {
    try {
      entity.renameSync(destPath);
      return;
    } on FileSystemException {
      // 上一次其实已经搬成功（目标出现、源消失）时按成功处理，避免误判。
      if (FileSystemEntity.typeSync(destPath) != FileSystemEntityType.notFound &&
          FileSystemEntity.typeSync(entity.path) ==
              FileSystemEntityType.notFound) {
        return;
      }
      if (attempt >= delaysMs.length) rethrow;
      sleep(Duration(milliseconds: delaysMs[attempt]));
    }
  }
}

/// 启动时调用：读 launcher.json → 搬迁旧 versions / installed → 统一游戏根
/// → 写标记。
///
/// 幂等：两个标记各自独立，已迁移过的那部分直接跳过。失败不写标记，下次
/// 启动再试一次；成功但仍有跳过的同名条目也写标记，避免反复扫盘。
///
/// 同时承担「游戏根统一」：没写过 `mcRootMigrated` 的老配置，这里一并切到
/// `<安装目录>/.minecraft`，并把原目录的版本收进版本库——首页（工作台）读的
/// 就是版本库，等到进游戏中心才整理会让升级后的第一屏看起来「游戏全没了」。
LegacyVersionsResult migrateLegacyVersionsOnStartup({
  required String dataDir,
  String? installDir,
  String? newRoot,
}) {
  const none = (moved: 0, skipped: 0, failed: 0, error: '');
  LauncherStore store;
  try {
    store = LauncherStore.load(dataDir);
  } catch (_) {
    return none;
  }

  final install = (installDir ?? AppConfig.appInstallDir()).trim();
  final root = (newRoot ?? AppConfig.defaultMinecraftRoot()).trim();
  if (install.isEmpty || root.isEmpty) return none;

  var moved = 0;
  var skipped = 0;
  var failed = 0;
  var error = '';
  // installed 搬完后要在 store.save() 之后再补登记：登记函数自己会重新
  // load 一份 launcher.json，先保存才不会把内存里刚改的条目覆盖掉。
  var packsMoved = false;

  if (!store.legacyVersionsMerged) {
    final r = migrateLegacyVersionsDir(installDir: install, newRoot: root);
    moved += r.moved;
    skipped += r.skipped;
    failed += r.failed;
    if (error.isEmpty) error = r.error;
    if (r.moved > 0) {
      // 版本文件已经搬走：原来登记在「安装目录本身」的条目不再有效，
      // 清掉它们，并立刻按新根重新登记——否则工作台/版本管理会短暂空列表，
      // 看起来像「游戏全没了」。
      final installNorm = _norm(install);
      store.gameLibrary.removeWhere((e) => _norm(e.root) == installNorm);
      // 当前游戏目录正是安装目录时，一并切到新根。
      if (_norm(store.minecraftDir) == installNorm) {
        store.minecraftDir = root;
      }
      _registerRootIntoLibrary(store, root);
    }
    if (r.failed == 0) store.legacyVersionsMerged = true;
  }

  if (!store.legacyInstalledMerged) {
    final r = migrateLegacyInstalledDir(installDir: install, newRoot: root);
    moved += r.moved;
    skipped += r.skipped;
    failed += r.failed;
    if (error.isEmpty) error = r.error;
    if (r.moved > 0) {
      packsMoved = true;
      // 包根的路径变了，旧条目（root = <安装目录>/installed/<包>）全部失效。
      _dropLibraryEntriesUnder(store, '${_norm(install)}/installed');
    }
    if (r.failed == 0) store.legacyInstalledMerged = true;
  }

  if (!store.legacyInstalledToVersionsMerged) {
    final r = migrateRootInstalledDir(root: root);
    moved += r.moved;
    skipped += r.skipped;
    failed += r.failed;
    if (error.isEmpty) error = r.error;
    if (r.moved > 0) {
      packsMoved = true;
      // 1.7.3～1.7.6 装在 <.minecraft>/installed 的包也换了位置。
      _dropLibraryEntriesUnder(store, '${_norm(root)}/installed');
    }
    if (r.failed == 0) store.legacyInstalledToVersionsMerged = true;
  }

  // 游戏根统一：老配置一次性切到 .minecraft；旧根（比如 PCL 目录）里的
  // 版本先收进版本库，避免切换后列表里凭空少一批。
  if (!store.mcRootMigrated) {
    final previous = store.minecraftDir.trim();
    if (previous.isNotEmpty && _norm(previous) != _norm(root)) {
      try {
        if (Directory(previous).existsSync()) {
          _registerRootIntoLibrary(store, previous);
        }
      } catch (_) {}
    }
    store.minecraftDir = root;
    final vanilla = store.vanillaInstallDir.trim();
    if (vanilla.isEmpty || _norm(vanilla) == _norm(install)) {
      store.vanillaInstallDir = root;
    }
    store.mcRootMigrated = true;
  }

  try {
    store.save();
  } catch (_) {
    // 写配置失败只影响下次是否重试，不阻断本次迁移。
  }
  // 包根搬完补登记：新位置是 `<root>/versions/<包>`，而包根里还有一层
  // versions，常规扫描不会把包本身登记成实例，必须在这里补上。
  if (packsMoved) _registerInstalledPacks(dataDir: dataDir, root: root);
  return (moved: moved, skipped: skipped, failed: failed, error: error);
}

/// 清掉版本库里根落在 [prefix] 之下的旧条目。
void _dropLibraryEntriesUnder(LauncherStore store, String prefix) {
  store.gameLibrary.removeWhere((e) {
    final v = _norm(e.root);
    return v == prefix || v.startsWith('$prefix/');
  });
}

/// 把 `<root>/versions` 下的每个整合包包根登记进版本库（只补缺）。
///
/// 复用安装时的登记逻辑，保证「装完直接进版本管理」和「升级搬完再登记」
/// 两条路径的展示口径（id、标题、隔离标注）完全一致。
void _registerInstalledPacks({required String dataDir, required String root}) {
  final sep = Platform.pathSeparator;
  final dir = Directory('$root${sep}versions');
  if (!dir.existsSync()) return;
  List<FileSystemEntity> subs;
  try {
    subs = dir.listSync();
  } catch (_) {
    return;
  }
  for (final e in subs) {
    if (e is! Directory) continue;
    final packName = _lastSegment(e.path);
    if (packName.isEmpty) continue;
    // 普通版本目录有 `<id>/<id>.json`，由 _registerRootIntoLibrary 负责；
    // 整合包的版本在包根「内部」的 versions 里，这里才需要补登记。
    if (File('${e.path}$sep$packName.json').existsSync()) continue;
    try {
      registerInstalledModpackInLibrary(
        dataDir: dataDir,
        targetDir: e.path,
        packName: packName,
      );
    } catch (_) {
      // 单个包登记失败不影响其它包。
    }
  }
}

/// 把某个游戏根下的实例登记进版本库（只补缺，不动已有条目）。
void _registerRootIntoLibrary(LauncherStore store, String root) {
  List<InstanceInfo> insts;
  try {
    insts = scanInstances(root, isolation: store.versionIsolation);
  } catch (_) {
    return;
  }
  if (insts.isEmpty) return;
  // 与 PCL 同口径：包根里每个 `versions/<id>` 各登记一条。
  for (final inst in insts) {
    final key = gameKey(root, inst.id);
    if (store.gameLibrary.any((e) => e.key == key)) continue;
    store.gameLibrary.add(
      GameScanEntry(
        key: key,
        root: root,
        id: inst.id,
        displayName: inst.displayName,
        displayFolder: displayFolderForRoot(root),
        mcVersion: inst.mcVersion,
        loader: inst.loader,
        modsCount: inst.modsEnabled,
        launchable: inst.launchable,
        isolated: inst.isolatedMods,
      ),
    );
  }
}

String _lastSegment(String path) {
  final parts = path
      .replaceAll('\\', '/')
      .split('/')
      .where((p) => p.isNotEmpty)
      .toList();
  return parts.isEmpty ? '' : parts.last;
}

String _norm(String p) =>
    p.trim().replaceAll('\\', '/').replaceAll(RegExp(r'/+$'), '').toLowerCase();
