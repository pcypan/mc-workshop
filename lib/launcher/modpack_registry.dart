/// 整合包安装后登记到「版本管理」。
///
/// 设计原则：
/// - 纯数据层：只读写 `launcher.json` 的 `gameLibrary`，不依赖任何 Widget，
///   方便在游戏中心 / 资源获取页 / 整合包汉化页三个入口共用，也便于单测。
/// - 尽力而为：任何失败（目录不存在、配置损坏）都静默返回 0，绝不让
///   「登记展示」反过来影响已经成功的整合包安装。
/// - 去重：按 `gameKey(<root>|<id>)` 去重，重复安装不会产生重复行。
library;

import 'dart:io';

import 'game_scanner.dart';
import 'instance.dart';
import 'launcher_store.dart';

/// 把刚安装好的整合包登记进版本管理列表。
///
/// [targetDir] 是整合包的安装目标目录：
/// - 若该目录本身是游戏根（`versions/<id>/<id>.json`），逐个登记其中的版本，
///   这些条目可直接点选启动；
/// - 否则（例如装到 `<.minecraft>/versions/<包名>` 但只有 mods/config 的
///   非标准包），登记一条指向该目录的整合包条目，至少让用户能在版本管理里
///   看到刚装的东西。
///
/// 返回本次新增的条目数。
int registerInstalledModpackInLibrary({
  required String dataDir,
  required String targetDir,
  required String packName,
  String mcVersion = '',
}) {
  try {
    final dir = targetDir.trim();
    if (dir.isEmpty || !Directory(dir).existsSync()) return 0;
    final store = LauncherStore.load(dataDir);
    final keys = store.gameLibrary.map((e) => e.key).toSet();
    var added = 0;
    var changed = false;

    final instances = scanInstances(dir, isolation: store.versionIsolation);
    // 与 PCL 同口径：一个 `versions/<id>` 一个实例，包根里的原版底包和
    // 加载器版各占一行，标题是各自文件夹名；包名走副标签。
    // 目标是常规游戏根（末段 .minecraft/minecraft）时副标签留空。
    final folder = displayFolderForRoot(dir);
    for (final inst in instances) {
      final k = gameKey(dir, inst.id);
      if (!keys.add(k)) {
        // 重复安装/升级：不新增行，但把上次的模组数、加载器等刷新掉，
        // 避免版本管理里一直显示旧信息。
        final idx = store.gameLibrary.indexWhere((e) => e.key == k);
        if (idx >= 0) {
          final old = store.gameLibrary[idx];
          if (old.root != dir ||
              old.displayName != inst.displayName ||
              old.displayFolder != folder ||
              old.mcVersion != inst.mcVersion ||
              old.loader != inst.loader ||
              old.modsCount != inst.modsEnabled ||
              old.isolated != inst.isolatedMods ||
              old.launchable != inst.launchable) {
            store.gameLibrary[idx] = GameScanEntry(
              key: k,
              root: dir,
              id: inst.id,
              displayName: inst.displayName,
              displayFolder: folder,
              mcVersion: inst.mcVersion,
              loader: inst.loader,
              modsCount: inst.modsEnabled,
              isolated: inst.isolatedMods,
              launchable: inst.launchable,
              isStar: old.isStar,
              hidden: old.hidden,
            );
            changed = true;
          }
        }
        continue;
      }
      store.gameLibrary.add(
        GameScanEntry(
          key: k,
          root: dir,
          id: inst.id,
          displayName: inst.displayName,
          displayFolder: folder,
          mcVersion: inst.mcVersion,
          loader: inst.loader,
          modsCount: inst.modsEnabled,
          isolated: inst.isolatedMods,
          launchable: inst.launchable,
        ),
      );
      added++;
      changed = true;
    }

    if (instances.isEmpty) {
      // 独立安装目录没有版本 json：登记一条指向该目录的整合包条目。
      final id = packName.trim().isEmpty ? '整合包' : packName.trim();
      final k = gameKey(dir, id);
      if (keys.add(k)) {
        store.gameLibrary.add(
          GameScanEntry(
            key: k,
            root: dir,
            id: id,
            displayName: id,
            mcVersion: mcVersion,
            loader: '',
            modsCount: 0,
            launchable: false,
          ),
        );
        added++;
        changed = true;
      }
    }

    if (changed) store.save();
    return added;
  } catch (_) {
    return 0;
  }
}

/// 单版本登记：原版 / 加载器装完后，把刚装出来的版本直接放进版本管理列表。
///
/// 与 [registerInstalledModpackInLibrary] 的区别：那个按「安装目录」整目录
/// 登记（整合包可能一次带出多个版本）；这里只认 [versionId] 指定的那一个，
/// 传空或目录里找不到时退回最近改动的版本（OptiFine 安装器自己起名，
/// 调用方拿不到 id）。
///
/// 返回登记好的版本 id；目录不可用或没有任何版本时返回空串。
String registerInstalledVersionInLibrary({
  required String dataDir,
  required String root,
  String versionId = '',
}) {
  try {
    final dir = root.trim();
    if (dir.isEmpty || !Directory(dir).existsSync()) return '';
    final store = LauncherStore.load(dataDir);
    final instances = scanInstances(dir, isolation: store.versionIsolation);
    if (instances.isEmpty) return '';

    final want = versionId.trim();
    InstanceInfo? target;
    for (final e in instances) {
      if (want.isNotEmpty && e.id == want) {
        target = e;
        break;
      }
    }
    target ??= _latestInstance(dir, instances) ?? instances.first;

    final k = gameKey(dir, target.id);
    final folder = displayFolderForRoot(dir);
    var changed = false;
    final i = store.gameLibrary.indexWhere((e) => e.key == k);
    if (i < 0) {
      store.gameLibrary.add(
        GameScanEntry(
          key: k,
          root: dir,
          id: target.id,
          displayName: target.displayName,
          mcVersion: target.mcVersion,
          loader: target.loader,
          modsCount: target.modsEnabled,
          isolated: target.isolatedMods,
          // 包根里每个版本各占一行，包名只作副标签，不顶标题。
          displayFolder: folder,
          launchable: target.launchable,
        ),
      );
      changed = true;
    } else {
      // 同一条目已存在：把上次算的模组数/隔离状态刷新掉（重装整合包后
      // mods 会变，旧值留着会让列表显示过期数字）。
      final old = store.gameLibrary[i];
      if (old.modsCount != target.modsEnabled ||
          old.isolated != target.isolatedMods ||
          old.launchable != target.launchable ||
          old.displayFolder != folder ||
          old.loader != target.loader ||
          old.mcVersion != target.mcVersion) {
        store.gameLibrary[i] = GameScanEntry(
          key: old.key,
          root: dir,
          id: target.id,
          displayName: target.displayName,
          displayFolder: folder,
          mcVersion: target.mcVersion,
          loader: target.loader,
          modsCount: target.modsEnabled,
          isolated: target.isolatedMods,
          launchable: target.launchable,
          isStar: old.isStar,
          hidden: old.hidden,
        );
        changed = true;
      }
    }
    if (changed) store.save();
    return target.id;
  } catch (_) {
    return '';
  }
}

/// 取版本目录里最近改动的那个版本：安装器自行命名（OptiFine）时，
/// 刚装出来的版本 json 一定是最新的。
InstanceInfo? _latestInstance(String root, List<InstanceInfo> list) {
  final sep = Platform.pathSeparator;
  InstanceInfo? best;
  DateTime? bestAt;
  for (final e in list) {
    try {
      final f = File('$root${sep}versions$sep${e.id}$sep${e.id}.json');
      if (!f.existsSync()) continue;
      final at = f.lastModifiedSync();
      if (bestAt == null || at.isAfter(bestAt)) {
        best = e;
        bestAt = at;
      }
    } catch (_) {
      // 单个版本目录读不到时间就跳过，不影响其它候选。
    }
  }
  return best;
}
