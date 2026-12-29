// 下载/安装/游戏根路径读取、迁移与目录创建。
part of 'app_config.dart';

mixin _AppConfigPaths on _AppConfigState {
  /// 资源获取页下载根目录（不含类型子目录）。
  String resourceDownloadRoot([String? installDir]) {
    final t = resourceDownloadDir.trim();
    return t.isNotEmpty ? t : AppConfig._defaultUnderInstall('downloads', installDir);
  }

  /// 整合包下载根目录。
  String modpackDownloadRoot([String? installDir]) {
    final t = modpackDownloadDir.trim();
    return t.isNotEmpty ? t : AppConfig._defaultUnderInstall('modpacks', installDir);
  }
  /// 整合包安装根目录（`<安装目录>/.minecraft/versions`）。
  ///
  /// 下载目录仍单独保留在 `<安装目录>/modpacks`（见 [modpackDownloadRoot]），
  /// 因为它是资源缓存而不是游戏数据，允许玩家单独指定盘符。
  String modpackInstallRoot([String? installDir]) {
    final t = modpackInstallDir.trim();
    if (t.isNotEmpty) return t;
    return AppConfig.modpackInstallDefault(installDir);
  }
  /// 游戏中心默认落点：游戏根（`.minecraft`），其下仍按版本隔离。
  ///
  /// 字段留空时按当前安装目录现算，指望「换安装目录后自动跟随」；
  /// [gameDir] 可注入已探测到的游戏根，取不到就回落 `<安装目录>/.minecraft`。
  String gameCenterRoot([String? gameDir]) {
    final t = gameCenterDownloadDir.trim();
    if (t.isNotEmpty) return t;
    return AppConfig.gameCenterDefault(gameDir);
  }
  /// 把「已被物化成绝对路径、其实只是默认值」的项还原成空，恢复「留空即跟随」。
  ///
  /// 1.7.35 及更早：首次启动会把空字段填成当时的绝对路径写盘（为了设置页输入框
  /// 不空白），换安装目录后这些值就永远指着旧目录。这里只清两种可以确定是默认值的：
  /// 1. 值恰好等于当前安装目录推导出的默认值；
  /// 2. 值是「另一个安装根 + 标准子路径」，且那个根下确实还留着本程序
  ///    （`mc_localizer_flutter.exe` 或 `userdata/config.json`）。
  ///
  /// 玩家手选到别处的路径不满足任何一条，原样保留。返回被清空的项数。
  int dropMaterializedDefaults({String? installDir, String? gameDir}) {
    final cur = AppConfig.appInstallDir(installDir).trim();
    var dropped = 0;

    void drop(String current, void Function(String) assign, List<String> tail) {
      final v = current.trim();
      if (v.isEmpty) return;
      final root = AppConfig._installRootOfDefault(v, tail);
      if (root == null) return;
      if ((cur.isNotEmpty && AppConfig._samePath(root, cur)) ||
          AppConfig._hasProgramSignature(root)) {
        assign('');
        dropped++;
      }
    }

    drop(resourceDownloadDir, (v) => resourceDownloadDir = v, ['downloads']);
    drop(modpackDownloadDir, (v) => modpackDownloadDir = v, ['modpacks']);
    drop(modpackInstallDir, (v) => modpackInstallDir = v, [
      '.minecraft',
      'versions',
    ]);

    // 游戏中心存的是游戏根本身，尾巴是 `.minecraft`；等于探测到的游戏根也算默认。
    final gc = gameCenterDownloadDir.trim();
    if (gc.isNotEmpty) {
      final g = (gameDir ?? '').trim();
      final isDetected = g.isNotEmpty && AppConfig._samePath(gc, g);
      final isDefaultHere = AppConfig._samePath(gc, AppConfig.defaultMinecraftRoot(installDir));
      if (isDetected || isDefaultHere) {
        gameCenterDownloadDir = '';
        dropped++;
      } else {
        drop(gameCenterDownloadDir, (v) => gameCenterDownloadDir = v, [
          '.minecraft',
        ]);
      }
    }
    return dropped;
  }
  /// 把旧版物化进配置的整合包安装路径迁到 PCL 式统一游戏根。
  ///
  /// 历史上有两代旧默认值：
  /// - v1.7.2 之前：`<安装目录>/installed`；
  /// - v1.7.3～1.7.6：`<安装目录>/.minecraft/installed`。
  ///
  /// 1.7.7 起整合包和原版共用 `<安装目录>/.minecraft/versions`，这里把
  /// **恰好等于上述旧默认值**的配置迁过去；玩家自己改过的任何路径都不动。
  /// 返回是否改动。
  ///
  /// 注意不能调用 [modpackInstallRoot]：那个 getter 会先读本字段（此时还是
  /// 旧值）并直接返回，导致「新路径 == 旧值」、迁移永远不触发。
  ///
  /// [installDir] 可注入以便单测。
  bool migrateLegacyModpackInstallDir([String? installDir]) {
    final base = AppConfig.appInstallDir(installDir);
    if (base.isEmpty) return false;
    final current = modpackInstallDir.trim();
    if (current.isEmpty) return false; // 留空走新默认，不需要迁移
    final newPath = AppConfig.modpackInstallDefault(installDir);
    if (newPath.isEmpty || AppConfig._samePath(current, newPath)) return false;
    final legacyRoots = <String>{
      '$base${Platform.pathSeparator}installed',
      '$base${Platform.pathSeparator}.minecraft'
          '${Platform.pathSeparator}installed',
    };
    if (legacyRoots.any((p) => AppConfig._samePath(current, p))) {
      modpackInstallDir = newPath;
      return true;
    }
    return false;
  }
  /// 把两套搬迁收成一个调用点：先搬旧安装根的绝对路径，再清空物化默认值。
  ///
  /// 顺序有依赖——relocate 把旧根路径改成当前根后，drop 才能认出
  /// 「其实等于当前默认值」并清空；反过来先 drop 会漏掉这批。
  /// 旧的 [relocateLegacyRootPaths] / [dropMaterializedDefaults] 保留为
  /// 薄包装，测试无需大改。
  PathNormalizeResult normalizeInstallPaths({
    String? installDir,
    String? gameDir,
  }) {
    final relocated = relocateLegacyRootPaths(installDir);
    final dropped = dropMaterializedDefaults(
      installDir: installDir,
      gameDir: gameDir,
    );
    return PathNormalizeResult(relocated, dropped);
  }
  /// 把「旧安装根下的绝对路径」整体搬到当前安装根。
  ///
  /// 场景：用户把程序从 `D:\MC 模组工坊` 搬到 `D:\MCWorkshop`（或重装到新目录），
  /// 配置里物化过的下载/安装/输出路径仍是旧绝对路径，而旧目录往往已被搬空——
  /// 界面显示旧名字、点下载落进空目录、整合包版本列表空白。
  ///
  /// 只处理**路径里含旧品牌目录名**的项：把该前缀换成当前安装根，其余子路径原样
  /// 保留；玩家自己选到别的盘符、不含旧品牌名的路径一律不动。返回改动条数。
  int relocateLegacyRootPaths([String? installDir]) {
    final base = AppConfig.appInstallDir(installDir).trim();
    if (base.isEmpty) return 0;
    // 当前安装根自己就带旧品牌名时不做替换，否则会无限自我拼接。
    final lowerBase = base.toLowerCase();
    if (AppConfig.legacyBrandTokens.any((t) => lowerBase.contains(t.toLowerCase()))) {
      return 0;
    }
    var changed = 0;
    void fix(String current, void Function(String) assign) {
      final next = AppConfig._relocateLegacyRoot(current, base);
      if (next != null && next != current) {
        assign(next);
        changed++;
      }
    }

    fix(resourceDownloadDir, (v) => resourceDownloadDir = v);
    fix(modpackDownloadDir, (v) => modpackDownloadDir = v);
    fix(modpackInstallDir, (v) => modpackInstallDir = v);
    fix(gameCenterDownloadDir, (v) => gameCenterDownloadDir = v);
    fix(workshopOutputDir, (v) => workshopOutputDir = v);
    return changed;
  }
  /// 启动时把「实际生效」的下载/安装目录在磁盘上建好（幂等，失败不影响启动）。
  ///
  /// 只创建安装路径相关的目录：资源获取的四个类型子目录、整合包下载目录、
  /// 整合包安装目录。游戏中心默认落在「该游戏版本目录」，属于玩家游戏数据，
  /// 由启动器自己管理，这里不预先创建，避免污染游戏目录。
  ///
  /// [installDir] 可注入以便单测；[onError] 收到不合法路径或创建失败的原因。
  /// 返回本次新建的目录数（已存在的不计）。
  int ensureDefaultDownloadDirs({
    String? installDir,
    void Function(String)? onError,
  }) {
    final sep = Platform.pathSeparator;
    final resRoot = resourceDownloadRoot(installDir);
    final packRoot = modpackDownloadRoot(installDir);
    final installRoot = modpackInstallRoot(installDir);
    final mcRoot = AppConfig.defaultMinecraftRoot(installDir);
    final paths = <String>[
      // PCL 式统一游戏根：安装目录下自带一个 .minecraft，原版/整合包都往里放。
      if (mcRoot.isNotEmpty) mcRoot,
      if (resRoot.isNotEmpty) ...[
        '$resRoot$sep${AppConfig.modFolder}',
        '$resRoot$sep${AppConfig.resourcePackFolder}',
        '$resRoot$sep${AppConfig.shaderFolder}',
        '$resRoot$sep${AppConfig.dataPackFolder}',
      ],
      if (packRoot.isNotEmpty) packRoot,
      if (installRoot.isNotEmpty) installRoot,
    ];
    var created = 0;
    for (final p in paths) {
      // 拒绝相对路径，免得在进程工作目录里意外建出一堆文件夹。
      final absolute =
          p.startsWith(sep) ||
          (p.length >= 3 && p[1] == ':' && (p[2] == sep || p[2] == '/'));
      if (!absolute) {
        onError?.call('不是绝对路径，已跳过自动创建：$p');
        continue;
      }
      try {
        final d = Directory(p);
        if (!d.existsSync()) {
          d.createSync(recursive: true);
          created++;
        }
      } catch (e) {
        onError?.call('无法创建目录 $p：$e');
      }
    }
    return created;
  }
}
