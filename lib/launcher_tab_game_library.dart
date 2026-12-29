// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherGameLibrary on LauncherTabState {
  Future<void> _bootstrap() async {
    // PCL 式统一游戏根：安装目录下自带一个 `.minecraft`，原版与整合包都
    // 落在其 `versions/`，按实例名隔离。老配置（没有迁移标记）一次性
    // 切过来，之后玩家自己选的目录不再被覆盖。
    //
    // 这里只改路径、不建目录（目录由安装流程/启动时的 ensureDefaultDownloadDirs
    // 负责），避免在 flutter run/test 这类开发环境下往 SDK 目录里乱建。
    final root = AppConfig.defaultMinecraftRoot();
    // 版本库里可能残留「解包临时目录」的条目（早先扫描整盘时扫进来的）。
    // 它和正式安装包重名，先清掉再谈其它迁移。
    _pruneWorkDirEntries();
    // 包根条目的模组数/隔离口径按磁盘刷新（隔离判定本轮改过）。
    _refreshPackRootEntries();
    // 旧布局迁移：`<安装目录>/versions` 并入 `<安装目录>/.minecraft/versions`。
    // 主入口在启动时（main），这里再兜一次：标记已写就立即返回，幂等。
    if (!_store.legacyVersionsMerged && root.isNotEmpty) {
      final r = migrateLegacyVersionsOnStartup(
        dataDir: widget.cfg.dataDir,
        newRoot: root,
      );
      if (r.moved > 0 || r.skipped > 0 || r.failed > 0) {
        widget.onLog('旧版目录整理：${_legacyTail(r)}');
        _store = _store.reload();
      }
    }
    if (!_store.mcRootMigrated) {
      final previous = _store.minecraftDir.trim();
      // 迁移前先把旧目录里的版本收进版本管理：列表读的是 gameLibrary，
      // 老配置里那个目录从没被扫描过（玩家只在设置里填了路径），
      // 直接换根会让原有几十个版本在左侧「凭空消失」。
      if (root.isNotEmpty &&
          previous.isNotEmpty &&
          _samePath(previous, root) == false &&
          Directory(previous).existsSync()) {
        final adopted = _adoptRootIntoLibrary(previous);
        if (adopted > 0) {
          widget.onLog('已把原游戏目录的 $adopted 个版本收进版本管理：$previous');
        }
      }
      if (root.isNotEmpty) {
        _store.minecraftDir = root;
        // 老版本把「安装目录」本身写进过 vanillaInstallDir，一并纠正。
        final vanilla = _store.vanillaInstallDir.trim();
        if (vanilla.isEmpty ||
            vanilla.replaceAll('\\', '/').toLowerCase() ==
                AppConfig.appInstallDir().replaceAll('\\', '/').toLowerCase()) {
          _store.vanillaInstallDir = root;
        }
      }
      _store.mcRootMigrated = true;
      _store.save();
      // 迁移改了游戏根：让宿主同步它的 store 副本（存档/体检/资源下载都读那份）。
      widget.onStoreChanged?.call();
    } else if (_store.minecraftDir.trim().isEmpty && root.isNotEmpty) {
      // 玩家清空过目录：仍回到默认根，不再去猜 PCL 的游戏目录。
      _store.minecraftDir = root;
      _store.save();
      widget.onStoreChanged?.call();
    }
    // 自愈：旧版本点选版本条目时把 `versions/<id>` 或 `versions/<包名>`
    // 写进了 minecraftDir，导致「游戏目录」指向单个实例、别的整合包从启动页
    // 消失。检测到这种形态就还原成它所属的 `.minecraft` 根（只改这一处
    // 字段，不动别的；selectedVersion 仍指向同一个版本 id，刷新后照常选中）。
    final currentDir = _store.minecraftDir.trim();
    if (currentDir.isNotEmpty) {
      final fixed = gameRootForDir(currentDir);
      if (_samePath(fixed, currentDir) == false) {
        _store.minecraftDir = fixed;
        _store.save();
        widget.onLog('已把游戏目录纠正回 .minecraft 根：$fixed（原为 $currentDir）');
        widget.onStoreChanged?.call();
      }
    }
    // 只有安装路径整个取不到时才退回自动探测。
    if (_store.minecraftDir.isEmpty) {
      final found = discoverMinecraftDirs(preferred: _store.minecraftDir);
      if (found.isNotEmpty) {
        _store.minecraftDir = found.first.path;
        _store.save();
      }
    }
    await _refreshAll();
    if (mounted) {
      widget.onLog(
        '启动器就绪：${_instances.length} 个实例，${_javas.length} 个 Java 运行时',
      );
    }
    // 清掉历史遗留的「无主」实例设置：对应版本早就不在了，留着只会在以后
    // 装进同名版本时被静默继承（老版本删记录不清 override 留下的债）。
    // 跑在版本列表首次构建时（跟本函数一起），pruneDanglingOverrides 内部
    // 已处理「当前游戏根不可达就整体跳过」。
    final pruned = _store.pruneDanglingOverrides();
    if (pruned.isNotEmpty) {
      _store.save();
      final names = pruned.take(3).join('、');
      widget.onLog(
        '已清理 ${pruned.length} 条无主实例设置（对应版本已不存在）：$names'
        '${pruned.length > 3 ? ' 等' : ''}',
      );
    }
    // 版本库体检：列表初次构建时异步跑一次，标出死记录但不自动删。
    // 放 isolate + 不 await，避免外接盘/网络盘的同步 IO 卡住首帧。
    unawaited(_runLibraryHealthCheck());
    // 资源索引后台更新：不 await、不弹窗、不阻塞启动。
    unawaited(_refreshAssetIndicesInBackground());
  }

  /// 体检当前版本库：把每条记录的 root / 实例 json 是否还在算成三态。
  ///
  /// 只更新 [_entryHealth] 供 UI 标灰与提示条使用，绝不改 gameLibrary：
  /// 外接盘没插、网络盘掉线都会让 root 暂时不可达，自动删等于帮用户丢记录。
  Future<void> _runLibraryHealthCheck() async {
    if (_checkingHealth || _store.gameLibrary.isEmpty) return;
    _checkingHealth = true;
    // 立刻让「复检」按钮变灰、提示文案转「复检中…」：体检要走 isolate，
    // 外接盘上可能要几秒，不刷新界面就像点了没反应。
    if (mounted) setState(() {});
    final snapshot = List<GameScanEntry>.from(_store.gameLibrary);
    try {
      final result = await probeLibraryHealthInIsolate(snapshot);
      if (!mounted) return;
      setState(() => _entryHealth = result);
      final dead = result.values
          .where((h) => h == EntryHealth.missing || h == EntryHealth.orphan)
          .length;
      if (dead > 0) {
        widget.onLog('版本库体检：$dead 条记录指向的目录/版本已不存在（未自动删除）');
      }
    } catch (e) {
      widget.onLog('版本库体检失败（不影响使用）：$e');
    } finally {
      _checkingHealth = false;
      if (mounted) setState(() {});
    }
  }

  /// PCL 式后台资源索引更新：按策略对每个已装实例判断是否今天已检查。
  /// 全部失败也只写日志（由 onWarn 上报），不影响启动。
  Future<void> _refreshAssetIndicesInBackground() async {
    final policy = _store.assetIndexPolicy;
    if (policy == kAssetIndexNever || _instances.isEmpty) return;
    final now = DateTime.now();
    final today = assetIndexDayKey(now);
    var checked = false;
    for (final inst in _instances) {
      // 嵌套包根的实例 json 在包根下：用外层 minecraftDir 会找错路径并抛异常。
      final root = inst.gameRoot.trim().isEmpty
          ? _store.minecraftDir
          : inst.gameRoot;
      final key = gameKey(root, inst.id);
      if (!shouldCheckAssetIndex(
        policy,
        _store.assetIndexCheckedAt[key],
        now,
      )) {
        continue;
      }
      _store.assetIndexCheckedAt[key] = today;
      checked = true;
      final r = await refreshAssetIndexInBackground(
        root,
        inst.id,
        force: policy == kAssetIndexAlways,
        cancel: () => !mounted,
      );
      if (!mounted) break;
      if (r.updated) widget.onLog(r.detail);
    }
    if (checked) _store.save();
  }

  /// 供外部模块（如原版游戏下载）安装完版本后刷新实例列表。
  Future<void> _refreshAll() async {
    if (_store.minecraftDir.isEmpty) {
      if (mounted) setState(() => _instances = const []);
      // 即使没设置游戏目录，Java 探测也要照常跑：Java 是全局运行环境，
      // 不该依赖 .minecraft 目录是否存在，否则首页永远显示"缺"。
      await _probeJava();
      return;
    }
    // 实例盘点放后台 isolate：避免点选版本时同步读 json / 列目录卡住 UI。
    final list = await scanInstancesInIsolate(
      _store.minecraftDir,
      isolation: _store.versionIsolation,
    );
    if (!mounted) return;
    setState(() {
      _instances = list;
      if (list.isNotEmpty) {
        // 选中身份是 (游戏根, 版本 id)：同一个版本 id 可能分属不同整合包根，
        // 只按 id 认会把高亮与启动对象指到别的包上。老配置没有 selectedRoot
        // 时先按 id 兜底，再回填真实根。
        final want = _store.selectedVersion;
        final wantRoot = _store.selectedRoot.trim();
        InstanceInfo? pick;
        if (want.isNotEmpty) {
          if (wantRoot.isNotEmpty) {
            for (final e in list) {
              if (e.id == want && sameGameRoot(e.gameRoot, wantRoot)) {
                pick = e;
                break;
              }
            }
          }
          pick ??= list.where((e) => e.id == want).firstOrNull;
        }
        if (pick == null && _selectedId != null) {
          pick = list.where((e) => e.id == _selectedId).firstOrNull;
        }
        pick ??= list.first;
        _selectedId = pick.id;
        _store.selectedVersion = pick.id;
        _store.selectedRoot = pick.gameRoot;
      }
    });
    // 左侧「版本管理」读的是持久化的 gameLibrary，这里把扫描结果同步进去，
    // 否则右边有实例、左边还是 0/0；顺带用最新口径覆盖模组数与隔离标记。
    _syncLibraryWithInstances();
    _store.save();
    // 选中项若是不再显示的原版底包（同包已有加载器版），跟着切过去。
    final beforeSel = _selectedId;
    _ensureSelectedHasLoader();
    if (mounted && _selectedId != beforeSel) setState(() {});
    await Future.wait([_probeJava(), _loadMods()]);
  }

  /// 选中的若是「同一个整合包里的原版底包」，而包内已有加载器版，
  /// 自动跟随到加载器版。
  ///
  /// 侧栏按「有加载器就屏蔽原版」的规则不再列出底包，如果仍拿它启动，
  /// 就会出现「列表里没有任何高亮、实际启动的却是那个隐形版本」的错位，
  /// 而且它没有加载器，进游戏后 300 个 Mod 全不生效。
  void _ensureSelectedHasLoader() {
    final cur = _instance;
    if (cur == null || !isVanillaLoaderName(cur.loader)) return;
    final pack = displayFolderForRoot(cur.gameRoot);
    if (pack.isEmpty) return;
    InstanceInfo? sibling;
    for (final e in _instances) {
      if (identical(e, cur) || (e.id == cur.id && e.gameRoot == cur.gameRoot)) {
        continue;
      }
      if (displayFolderForRoot(e.gameRoot) != pack) continue;
      if (isVanillaLoaderName(e.loader)) continue;
      if (e.mcVersion != cur.mcVersion || !e.launchable) continue;
      final newer =
          sibling == null ||
          (e.lastModified?.isAfter(sibling.lastModified ?? DateTime(0)) ??
              false);
      if (newer) sibling = e;
    }
    if (sibling == null) return;
    _selectedId = sibling.id;
    _store.selectedVersion = sibling.id;
    _store.selectedRoot = sibling.gameRoot;
    _store.save();
  }

  /// 把某个游戏根下的实例批量收进版本管理（不切当前目录）。
  ///
  /// 只为「迁移/扫描」这类批量收录服务：已存在的 key 跳过，返回新增条数。
  int _adoptRootIntoLibrary(String dir) {
    List<InstanceInfo> insts;
    try {
      insts = scanInstances(dir, isolation: _store.versionIsolation);
    } catch (_) {
      return 0;
    }
    if (insts.isEmpty) return 0;
    final lib = _store.gameLibrary;
    var added = 0;
    for (final inst in insts) {
      final key = gameKey(dir, inst.id);
      if (lib.any((e) => e.key == key)) continue;
      lib.add(
        GameScanEntry(
          key: key,
          root: dir,
          id: inst.id,
          displayName: inst.displayName,
          // 自包含整合包根不是 .minecraft：记下包名，列表里才能和别的版本区分。
          displayFolder: displayFolderForRoot(dir),
          mcVersion: inst.mcVersion,
          loader: inst.loader,
          modsCount: inst.modsEnabled,
          launchable: inst.launchable,
          isolated: inst.isolatedMods,
        ),
      );
      added++;
    }
    return added;
  }

  bool _samePath(String a, String b) =>
      a
          .trim()
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'/+$'), '')
          .toLowerCase() ==
      b
          .trim()
          .replaceAll('\\', '/')
          .replaceAll(RegExp(r'/+$'), '')
          .toLowerCase();

  /// [path] 是 [parent] 本身或它下面的子目录（大小写、分隔符归一）。
  bool _insidePath(String path, String parent) {
    String n(String s) => s
        .trim()
        .replaceAll('\\', '/')
        .replaceAll(RegExp(r'/+$'), '')
        .toLowerCase();
    final p = n(path);
    final base = n(parent);
    return p == base || p.startsWith('$base/');
  }

  /// 清掉早先被扫描进版本库的「解包临时目录」条目。
  ///
  /// `modpack_work/<包名>` 是安装/汉化过程的中间目录，不是游戏的安装位置：
  /// 它和 `installed` 里同一个正式包共用包名和内嵌版本名，列表里就成了
  /// 「同名同模组」的两三行；而临时目录迟早会被清掉，条目随即变死链。
  void _pruneWorkDirEntries() {
    final work = '${widget.cfg.dataDir}${Platform.pathSeparator}modpack_work';
    final before = _store.gameLibrary.length;
    _store.gameLibrary.removeWhere((e) => _insidePath(e.root, work));
    final removed = before - _store.gameLibrary.length;
    if (removed > 0) {
      _store.save();
      widget.onLog('已清理 $removed 条解包临时目录条目（不是正式安装位置）');
    }
  }

  /// 按磁盘重算自包含包根里每个版本的模组数 / 隔离状态。
  ///
  /// 包根现在按 PCL 的实例边界逐版本各占一行，所以这里也逐个版本对齐：
  /// 老版本只登记过一条（主实例），这次升级会把包内其余版本补进列表，
  /// 同时用最新口径覆盖模组数与隔离标记。
  /// `_syncLibraryWithInstances` 只覆盖当前游戏根，其它包根在这里补。
  void _refreshPackRootEntries() {
    final roots = <String>{};
    for (final e in _store.gameLibrary) {
      if (isSelfContainedPackRoot(e.root)) roots.add(e.root);
    }
    if (roots.isEmpty) return;
    var changed = false;
    for (final root in roots) {
      List<InstanceInfo> insts;
      try {
        insts = scanInstances(root, isolation: _store.versionIsolation);
      } catch (_) {
        continue;
      }
      if (insts.isEmpty) continue;
      final folder = displayFolderForRoot(root);
      for (final inst in insts) {
        final key = gameKey(root, inst.id);
        final i = _store.gameLibrary.indexWhere((e) => e.key == key);
        if (i < 0) {
          _store.gameLibrary.add(
            GameScanEntry(
              key: key,
              root: root,
              id: inst.id,
              displayName: inst.displayName,
              displayFolder: folder,
              mcVersion: inst.mcVersion,
              loader: inst.loader,
              modsCount: inst.modsEnabled,
              launchable: inst.launchable,
              isolated: inst.isolatedMods,
            ),
          );
          changed = true;
          continue;
        }
        final old = _store.gameLibrary[i];
        if (old.modsCount == inst.modsEnabled &&
            old.isolated == inst.isolatedMods &&
            old.launchable == inst.launchable &&
            old.loader == inst.loader &&
            old.mcVersion == inst.mcVersion &&
            old.displayFolder == folder) {
          continue;
        }
        _store.gameLibrary[i] = GameScanEntry(
          key: old.key,
          root: root,
          id: inst.id,
          displayName: inst.displayName,
          displayFolder: folder,
          mcVersion: inst.mcVersion,
          loader: inst.loader,
          modsCount: inst.modsEnabled,
          launchable: inst.launchable,
          isolated: inst.isolatedMods,
          isStar: old.isStar,
          hidden: old.hidden,
        );
        changed = true;
      }
    }
    if (changed) _store.save();
  }

  /// 旧版目录整理的日志尾巴（迁移结果 → 一句人话）。
  String _legacyTail(LegacyVersionsResult r) {
    final parts = <String>[
      if (r.moved > 0) '已迁入 ${r.moved} 个版本',
      if (r.skipped > 0) '${r.skipped} 个同名版本保留在原处',
      if (r.failed > 0) '${r.failed} 个移动失败（${r.error}）',
    ];
    return '${parts.join('，')} → ${AppConfig.defaultMinecraftRoot()}';
  }

  /// 把当前根下的实例同步进「版本管理」列表（gameLibrary）。
  ///
  /// 列表渲染读的是持久化库，而 [_refreshAll] 只更新内存里的实例：
  /// 不同步就会出现「右边有版本、左边还是 0/0」，首次进游戏中心尤其明显。
  /// 同时用最新扫描结果覆盖模组数与隔离标记，避免旧隔离口径的值一直留着。
  void _syncLibraryWithInstances() {
    final root = _store.minecraftDir.trim();
    if (root.isEmpty || _instances.isEmpty) return;
    final lib = _store.gameLibrary;
    // 与 PCL 同口径：`versions/<id>` 一个目录就是一个实例，包根也不例外。
    // 包内原版底包和加载器版各占一行，标题是各自的文件夹名，包名走副标签。
    final insts = _instances;
    var changed = false;
    for (final inst in insts) {
      // 实例可能属于嵌套的包根（`<根>/versions/<包名>/versions/<id>`）：
      // key/root/副标签都按实例真实根记，否则同一个版本会在列表里出现两份
      // （父根一份、包根一份），点哪份对应的 libraries 还都不一样。
      final owner = inst.gameRoot.trim().isEmpty ? root : inst.gameRoot;
      final folder = owner == root
          ? displayFolderForRoot(root)
          : displayFolderForRoot(owner);
      final key = gameKey(owner, inst.id);
      final idx = lib.indexWhere((e) => e.key == key);
      if (idx < 0) {
        lib.add(
          GameScanEntry(
            key: key,
            root: owner,
            id: inst.id,
            displayName: inst.displayName,
            displayFolder: folder,
            mcVersion: inst.mcVersion,
            loader: inst.loader,
            modsCount: inst.modsEnabled,
            launchable: inst.launchable,
            isolated: inst.isolatedMods,
          ),
        );
        changed = true;
        continue;
      }
      final old = lib[idx];
      if (old.modsCount == inst.modsEnabled &&
          old.isolated == inst.isolatedMods &&
          old.launchable == inst.launchable &&
          old.loader == inst.loader &&
          old.mcVersion == inst.mcVersion &&
          // 老配置里存的是「加载器 · 版本」旧格式，扫描一次就换成文件夹名。
          old.displayName == inst.displayName) {
        continue;
      }
      lib[idx] = GameScanEntry(
        key: old.key,
        root: old.root,
        id: old.id,
        displayName: inst.displayName,
        displayFolder: old.displayFolder,
        mcVersion: inst.mcVersion,
        loader: inst.loader,
        modsCount: inst.modsEnabled,
        launchable: inst.launchable,
        isolated: inst.isolatedMods,
        isStar: old.isStar,
        hidden: old.hidden,
      );
      changed = true;
    }
    if (changed) _store.save();
  }

  /// Java 安装根候选：首选数据目录（历史位置），其后是程序目录便携、
  /// 本机应用数据、临时目录。数据目录被安全软件或 ACL 拒绝写入时，
  /// [downloadJava] 会按这个顺序换一个真正可写的根。
  List<JavaRootCandidate> _javaFallbackRoots() {
    final dataDir = widget.cfg.dataDir;
    final roots = javaRootCandidates(
      dataDir: dataDir,
      exeDir: AppConfig.appInstallDir(),
    );
    // 上次回退过的根插到第二位，省得每次重新探测一遍不可写的目录。
    final hint = readJavaRootHint(dataDir);
    if (hint != null &&
        !roots.any((r) => r.path.toLowerCase() == hint.toLowerCase())) {
      roots.insert(1, JavaRootCandidate(hint, '上次使用的目录'));
    }
    return roots;
  }

  /// 记住这次实际用的安装根：回退到别处时下次探测要能找到那套 Java。
  void _memoJavaRoot(String root) {
    if (root.isEmpty) return;
    final def = '${widget.cfg.dataDir}${Platform.pathSeparator}java';
    if (root.toLowerCase() == def.toLowerCase()) return;
    writeJavaRootHint(widget.cfg.dataDir, root);
    widget.onLog(
      '数据目录下的 java 文件夹写不进去（可能被安全软件拦截），'
      '已改存到 $root',
    );
  }

  Future<void> _probeJava() async {
    if (!mounted) return;
    setState(() => _probingJava = true);
    try {
      // Java 探测要逐个跑 `java -version`（同步 Process.runSync）+ 翻注册表，
      // 实测几百毫秒。放进后台 isolate，避免启动/刷新时占住 UI 线程造成卡顿。
      // 注意闭包只捕获 String/List<String> 纯数据，不能带 this。
      final mcDir = _store.minecraftDir;
      // 装 Java 时数据目录不可写会回退到别的根，这里跟着找一遍。
      final javaRootHint = readJavaRootHint(widget.cfg.dataDir);
      final extraRoots = <String>[
        '${widget.cfg.dataDir}${Platform.pathSeparator}java',
        ?javaRootHint,
      ];
      final javas = await findJavaRuntimesInIsolate(
        minecraftDir: mcDir,
        extraRoots: extraRoots,
      );
      if (!mounted) return;
      setState(() => _javas = javas);
    } catch (e) {
      widget.onWarn('探测 Java 失败：$e');
    } finally {
      if (mounted) setState(() => _probingJava = false);
    }
  }

  /// Java 扫把按钮入口：后台重新探测一次，然后弹出完整清单。
  /// 清单里可选用某 Java 为默认、恢复自动选择、打开其安装目录。
  Future<void> _scanJavaAndShow() async {
    widget.onLog('正在扫描本机 Java 环境…');
    await _probeJava();
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => JavaEnvDialog(
        javas: _javas,
        currentPath: _store.javaPath,
        requiredMajor: _requiredJava,
        scanning: _probingJava,
        onPick: (path) {
          _store.javaPath = path;
          _store.save();
          widget.onLog(
            path.isEmpty
                ? '已恢复 Java 自动选择'
                : '已设默认 Java：${_javas.where((j) => j.path == path).map((j) => j.label).join()}',
          );
          if (mounted) setState(() {});
        },
        onOpenFolder: (home) {
          if (home.isNotEmpty) LauncherTabState._openPath(home);
        },
      ),
    );
  }
}
