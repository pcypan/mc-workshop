/// 旧版布局迁移：把 `<安装目录>\versions` 里的版本搬进
/// `<安装目录>\.minecraft\versions`。
///
/// 背景：v1.7.2 之前原版下载默认装到「安装目录/versions」，新版统一成
/// 「安装目录/.minecraft/versions」。放着不管会出现两套版本目录：启动器只认
/// 新的那套，旧版本在界面上「消失」，但磁盘还占着几个 G。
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
}) {
  const none = (moved: 0, skipped: 0, failed: 0, error: '');
  final sep = Platform.pathSeparator;
  final install = installDir.trim();
  final root = newRoot.trim();
  if (install.isEmpty || root.isEmpty) return none;
  if (_norm(install) == _norm(root)) return none;

  final legacy = Directory('$install${sep}versions');
  if (!legacy.existsSync()) return none;

  List<FileSystemEntity> entries;
  try {
    entries = legacy.listSync();
  } catch (e) {
    return (moved: 0, skipped: 0, failed: 0, error: '$e');
  }
  if (entries.isEmpty) return none;

  final target = Directory('$root${sep}versions');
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
    if (FileSystemEntity.typeSync(destPath) !=
        FileSystemEntityType.notFound) {
      // 目标已有同名版本：保留右边（玩家现役实例），源留着让用户自己处理。
      skipped++;
      continue;
    }
    try {
      if (e is Directory) {
        e.renameSync(destPath);
      } else if (e is File) {
        e.renameSync(destPath);
      } else {
        continue;
      }
      moved++;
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

/// 启动时调用：读 launcher.json → 搬迁旧 versions → 统一游戏根 → 写标记。
///
/// 幂等：已迁移过（`legacyVersionsMerged`）直接返回全 0。失败不写标记，
/// 下次启动再试一次；成功但仍有跳过的同名版本也写标记，避免反复扫盘。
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

  var r = none;
  if (!store.legacyVersionsMerged) {
    r = migrateLegacyVersionsDir(installDir: install, newRoot: root);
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
  return r;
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
  final plainRoot = isMinecraftRoot(root);
  for (final inst in insts) {
    final key = gameKey(root, inst.id);
    if (store.gameLibrary.any((e) => e.key == key)) continue;
    store.gameLibrary.add(
      GameScanEntry(
        key: key,
        root: root,
        id: inst.id,
        displayName: inst.displayName,
        displayFolder: plainRoot ? '' : lastFolderName(root),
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

String _norm(String p) => p
    .trim()
    .replaceAll('\\', '/')
    .replaceAll(RegExp(r'/+$'), '')
    .toLowerCase();
