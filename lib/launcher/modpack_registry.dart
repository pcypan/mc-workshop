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
/// - 否则（例如装到独立的 `installed/<包名>`，只有 mods/config），登记一条
///   指向该目录的整合包条目，至少让用户能在版本管理里看到刚装的东西。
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

    final instances = scanInstances(dir);
    // 自包含整合包登记：id 保留 MC 版本号（启动要用 versions/<id>/），
    // 但主标题显示安装时的文件夹名（dirname(targetDir)）。目标是常规游戏根
    // （末段 .minecraft/minecraft）时不改，保持原版版本名行为。
    final folderName = lastFolderName(dir);
    final showFolder = instances.isNotEmpty && !isMinecraftRoot(dir);
    for (final inst in instances) {
      final k = gameKey(dir, inst.id);
      if (!keys.add(k)) continue;
      store.gameLibrary.add(
        GameScanEntry(
          key: k,
          root: dir,
          id: inst.id,
          displayName: inst.displayName,
          displayFolder: showFolder ? folderName : '',
          mcVersion: inst.mcVersion,
          loader: inst.loader,
          modsCount: inst.modsEnabled,
          launchable: inst.launchable,
        ),
      );
      added++;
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
      }
    }

    if (added > 0) store.save();
    return added;
  } catch (_) {
    return 0;
  }
}
