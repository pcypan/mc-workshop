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
        widget.onLog(
          '已把游戏目录纠正回 .minecraft 根：$fixed（原为 $currentDir）',
        );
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

  Future<void> _loadMods() async {
    final inst = _instance;
    if (inst == null || _store.minecraftDir.isEmpty) {
      if (mounted) {
        setState(() {
          _mods = const [];
          _modsDir = '';
        });
      }
      return;
    }
    final dir = modsDirFor(
      inst.gameRoot,
      inst,
      isolation: _store.isolationFor(inst.id, root: inst.gameRoot),
    );
    final dirToScan = Directory(dir).existsSync() ? dir : '';
    if (mounted) {
      setState(() {
        _loadingMods = true;
        _modsDir = dirToScan;
      });
    }
    try {
      final mods = dirToScan.isEmpty
          ? const <ModEntry>[]
          : await loadModsInIsolate(dirToScan);
      if (!mounted) return;
      setState(() => _mods = mods);
      // 异步补中文名（联网查 MC百科 + 会话缓存），查到后局部更新，
      // 绝不阻塞模组列表首次渲染；失败静默保持英文名。
      _enrichModsZhNames(mods);
    } catch (e) {
      widget.onWarn('读取 mods 失败：$e');
      if (mounted) setState(() => _mods = const []);
    } finally {
      if (mounted) setState(() => _loadingMods = false);
    }
  }

  /// 给刚加载的模组列表补中文名（版本管理实例页展示用）。
  ///
  /// 优先级：本地映射表（翻译前锁定的身份 / 上次联网结果）> MC百科在线查询。
  /// 命中本地表立即填充、不发任何网络请求；未命中才联网，查到后回写映射表，
  /// 下次（尤其是汉化后文件名不变时）直接命中，不再依赖已经失效的哈希。
  /// 查询带会话缓存 + 限量，查不到就保持英文名，不写日志打扰用户。
  Future<void> _enrichModsZhNames(List<ModEntry> mods) async {
    final dataDir = widget.cfg.dataDir;
    // 动态表：翻译前哈希锁定 / MOD 管理在线回写，运行期可写。
    final modsStore = ZhNameStore(
      '$dataDir${Platform.pathSeparator}$kModsNameFileName',
      seedBuiltin: false,
    );
    // 静态表：内置 WikiEntries + 离线爬虫数据，只读兜底。
    // 首次打开本页时若静态表还没生成，会补一次内置导入写盘，之后不再变。
    final staticStore = ZhNameStore(
      '$dataDir${Platform.pathSeparator}$kResourceNamesFileName',
      readOnly: true,
    );
    staticStore.save(); // 仅首次补内置对照落盘；之后内容固定不再写
    final modsTable = modsStore.table;
    final staticTable = staticStore.table;

    // ① 先查动态表（翻译锁定的身份 / 上次回写），未命中再查静态表（内置对照）。
    // 以 fileName 为关联键，记录命中表的中文名；两表都没有的进入待联网队列。
    final cachedZh = <String, String>{}; // fileName -> 中文名（来自表）
    final pendingQueries = <String, String>{}; // fileName -> 清理后的查询词
    for (final m in mods) {
      if (m.zhName.isNotEmpty) continue;
      final dynamicRec = modsTable.lookupByFileNameOrSlug(m.fileName, m.modId);
      final rec = (dynamicRec != null && dynamicRec.chinese.isNotEmpty)
          ? dynamicRec
          : staticTable.lookupByFileNameOrSlug(m.fileName, m.modId);
      if (rec != null && rec.chinese.isNotEmpty) {
        cachedZh[m.fileName] = rec.chinese;
      } else {
        final q = cleanModQuery(m.modName.isNotEmpty ? m.modName : m.fileName);
        if (q.isNotEmpty) pendingQueries[m.fileName] = q;
      }
    }

    // 先把缓存命中的立即写回列表（不发网络请求）。
    if (cachedZh.isNotEmpty && mounted) {
      setState(() {
        _mods = [
          for (final m in _mods)
            m.copyWithZhName(cachedZh[m.fileName] ?? m.zhName),
        ];
      });
    }
    if (pendingQueries.isEmpty) return;

    // ② 未命中才联网查 MC百科。
    final zhMap = await lookupModZhNames(pendingQueries.values);
    if (zhMap.isEmpty || !mounted) return;

    // ③ 回写动态表（按文件名，保留翻译前锁定的身份字段），下次直接命中。
    // 静态表固定不变，绝不在这里写入。
    final now = DateTime.now().millisecondsSinceEpoch;
    final onlineZh = <String, String>{}; // fileName -> 中文名（来自网络）
    for (final entry in pendingQueries.entries) {
      final zh = zhMap[entry.value] ?? '';
      if (zh.isEmpty) continue;
      onlineZh[entry.key] = zh;
      final m = mods.firstWhere(
        (x) => x.fileName == entry.key,
        orElse: () => const ModEntry(
          fileName: '',
          path: '',
          enabled: true,
          sizeBytes: 0,
          modId: '',
          modName: '',
          modVersion: '',
          loaderKind: '未知',
          hasZhCn: false,
        ),
      );
      final existing = modsTable.lookupByFileName(entry.key);
      modsStore.putRecord(
        entry.key,
        ModNameRecord(
          english: m.modName.isNotEmpty
              ? m.modName
              : (existing?.english ?? entry.value),
          chinese: zh,
          modId: m.modId.isNotEmpty ? m.modId : (existing?.modId ?? ''),
          projectId: existing?.projectId ?? '',
          originalSha1: existing?.originalSha1 ?? '',
          source: kModNameSourceMcmod,
          updatedAt: now,
        ),
      );
    }
    modsStore.save();

    // ④ 把联网查到的中文名写回列表（仍以 fileName 关联，不依赖 modName 清理）。
    if (onlineZh.isNotEmpty && mounted) {
      setState(() {
        _mods = [
          for (final m in _mods)
            m.copyWithZhName(onlineZh[m.fileName] ?? m.zhName),
        ];
      });
    }
  }

  /// 警告通道本身偶尔也会因页面刚销毁而抛错；这里兜住，避免「提示失败」
  /// 反过来把原本已捕获的扫描/选目录异常变成未捕获异常（表现为红屏崩溃）。
  void _safeWarn(String msg) {
    try {
      widget.onWarn(msg);
    } catch (_) {
      // 静默降级：原始异常已在调用处走日志，这里不再向上抛。
    }
  }

  Future<void> _pickMinecraftDir() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择 .minecraft 目录（含 versions 文件夹）',
      );
      if (dir == null) return;
      if (!Directory(dir).existsSync()) return;
      // 玩家可能点到 `<.minecraft>/versions/<包名>` 这种实例目录：
      // 还原成真正的 .minecraft 根，避免把整体游戏目录指到单个实例上。
      final root = gameRootForDir(dir);
      _store.minecraftDir = root;
      _store.save();
      _store.selectedVersion = '';
      _store.selectedRoot = '';
      widget.onLog('游戏目录切换到：$root');
      await _refreshAll();
    } catch (e) {
      _safeWarn('选择游戏目录失败：$e');
    }
  }

  /// 顶部「选择扫描目录」：选一个文件夹（或盘符）后立即递归扫描其中的
  /// Minecraft 游戏，结果直接进左侧版本管理栏。与「选择目录」的区别是——
  /// 后者只切换 .minecraft 根，这里会主动把扫到的所有版本列出来供选择。
  Future<void> _pickScanDir() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择要扫描的文件夹或磁盘（会自动查找其中的游戏）',
      );
      if (dir == null || dir.trim().isEmpty) return;
      if (!Directory(dir).existsSync()) {
        _safeWarn('扫描目录不存在：$dir');
        return;
      }
      await _runGameScan(dir, '正在扫描 $dir');
    } catch (e) {
      // file_picker 在部分 Windows 环境弹框/取路径时会抛平台异常：
      // 这是 async void 回调，异常逃逸会直接触发全局错误处理（红屏）。
      _safeWarn('选择扫描目录失败：$e');
    }
  }

  // ==================== 版本管理（扫描本机游戏） ====================

  /// 导入本地 jar + json 成为可启动版本。
  ///
  /// 分别选两个文件（file_picker 没有多类型一次选两个的跨平台 API），
  /// json 决定版本 id，导入后刷新版本库并选中新版本。
  Future<void> _importCustomVersion() async {
    try {
      final jsonPick = await FilePicker.platform.pickFiles(
        dialogTitle: '选择版本 json（如 1.20.1.json）',
        type: FileType.custom,
        allowedExtensions: const ['json'],
      );
      if (jsonPick == null || jsonPick.files.isEmpty) return;
      final jsonPath = jsonPick.files.single.path;
      if (jsonPath == null || jsonPath.isEmpty) return;

      final detectedId = inspectVersionJson(jsonPath);
      if (detectedId.isEmpty) {
        _safeWarn('这个 json 不是有效的版本描述（缺 id / libraries / 启动参数）');
        return;
      }

      final jarPick = await FilePicker.platform.pickFiles(
        dialogTitle: '选择版本 jar（如 $detectedId.jar）',
        type: FileType.custom,
        allowedExtensions: const ['jar'],
      );
      if (jarPick == null || jarPick.files.isEmpty) return;
      final jarPath = jarPick.files.single.path;
      if (jarPath == null || jarPath.isEmpty) return;

      final root = _store.minecraftDir.isNotEmpty
          ? _store.minecraftDir
          : AppConfig.defaultMinecraftRoot();
      final r = importCustomVersion(
        minecraftDir: root,
        jarPath: jarPath,
        jsonPath: jsonPath,
      );
      if (!r.ok) {
        _safeWarn(r.message);
        return;
      }
      widget.onLog(r.message);
      await refreshInstances();
    } catch (e) {
      _safeWarn('导入版本失败：$e');
    }
  }

  /// 选一个文件夹递归扫描。扫描放 isolate，主线程只更新进度文案。
  Future<void> _scanGamesFromFolder() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择要扫描的文件夹（会在其中递归查找游戏）',
      );
      if (dir == null || dir.trim().isEmpty) return;
      if (!Directory(dir).existsSync()) {
        _safeWarn('扫描目录不存在：$dir');
        return;
      }
      await _runGameScan(dir, '正在扫描 $dir');
    } catch (e) {
      _safeWarn('选择扫描文件夹失败：$e');
    }
  }

  /// 扫描整盘：先列出本机固定盘符让用户选，再递归扫描。
  Future<void> _scanGamesFromDrive() async {
    final drives =
        <String>[
          for (var c = 'A'.codeUnitAt(0); c <= 'Z'.codeUnitAt(0); c++)
            '${String.fromCharCode(c)}:${Platform.pathSeparator}',
        ].where((d) {
          try {
            return Directory(d).existsSync();
          } catch (_) {
            return false;
          }
        }).toList();
    if (drives.isEmpty) {
      _safeWarn('没有检测到可扫描的磁盘分区');
      return;
    }
    if (!mounted) return;
    String? picked;
    try {
      picked = await showDialog<String>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: const Text('选择要扫描的磁盘'),
          children: [
            for (final d in drives)
              SimpleDialogOption(
                onPressed: () => Navigator.of(ctx).pop(d),
                child: Text(d, style: const TextStyle(fontSize: 13)),
              ),
          ],
        ),
      );
    } catch (e) {
      _safeWarn('打开磁盘选择框失败：$e');
      return;
    }
    if (picked == null) return;
    await _runGameScan(picked, '正在扫描磁盘 $picked（可能较慢，可继续用其它功能）');
  }

  Future<void> _runGameScan(String path, String message) async {
    if (_scanningGames) return;
    if (mounted) {
      setState(() {
        _scanningGames = true;
        _scanMessage = message;
      });
    }
    try {
      final normalized = path.replaceAll('\\', '/').toLowerCase();
      // 借鉴 PCL2：先算轻量目录指纹（只列目录名+mtime），同一起点且指纹
      // 未变就复用上次结果，跳过耗时的逐版本 json 解析。指纹在 isolate 算。
      final signature = await gameScanSignatureInIsolate(path);
      final canReuse =
          normalized == _store.lastScanPath.toLowerCase() &&
          signature.isNotEmpty &&
          signature == _store.lastScanSignature &&
          _store.lastScanEntries.isNotEmpty;
      final List<GameScanEntry> found;
      if (canReuse) {
        found = _store.lastScanEntries;
        widget.onLog('版本目录未变化，复用上次扫描结果（${found.length} 个）');
      } else {
        found = await scanGameVersionsInIsolate(
          path,
          isolation: _store.versionIsolation,
          // 软件自己的解包临时目录不算游戏：扫进来会和 installed 里装好的
          // 同一个包重复，清目录后还留下死条目。
          skipRoots: [
            '${widget.cfg.dataDir}${Platform.pathSeparator}modpack_work',
          ],
        );
        _store.lastScanPath = path;
        _store.lastScanSignature = signature;
        _store.lastScanEntries = List<GameScanEntry>.from(found);
      }
      if (!mounted) return;
      final before = _store.gameLibrary.length;
      // 按 key 合并：扫描到的版本用磁盘事实覆盖同 key 的旧记录（死记录一旦
      // 重新出现就自然恢复 alive），但保留用户的手工字段——isStar、
      // displayFolder、hidden。只有真正没见过的 key 才新增。
      //
      // 注意：这里不做「found 里没有的 key 就删」——外接盘没插时那些版本
      // 扫不到，删了等于丢记录；它们由体检标灰，等用户手动清理。
      final byKey = {for (final e in _store.gameLibrary) e.key: e};
      var refreshed = 0;
      for (final e in found) {
        final old = byKey[e.key];
        if (old == null) {
          _store.gameLibrary.add(e);
          byKey[e.key] = e;
        } else {
          final i = _store.gameLibrary.indexWhere((x) => x.key == e.key);
          if (i >= 0) {
            _store.gameLibrary[i] = e.copyWith(
              isStar: old.isStar,
              displayFolder: old.displayFolder.isNotEmpty
                  ? old.displayFolder
                  : e.displayFolder,
              hidden: old.hidden || e.hidden,
            );
            refreshed++;
          }
        }
      }
      _store.save();
      final added = _store.gameLibrary.length - before - refreshed;
      widget.onLog(
        '游戏扫描完成：$path，找到 ${found.length} 个版本，新增 $added 个，更新 $refreshed 个',
      );
      // 扫描改了磁盘事实：体检结果里这些 key 必然已 alive，同步剔除旧标记。
      if (mounted) {
        setState(() {
          for (final e in found) {
            _entryHealth[e.key] = EntryHealth.alive;
          }
        });
      }
    } catch (e) {
      _safeWarn('扫描游戏失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _scanningGames = false;
          _scanMessage = '';
        });
      }
    }
  }

  /// 选择一个扫描到的游戏：切换游戏根与当前版本，刷新实例/Java/mods。
  ///
  /// 死记录（体检判 missing/orphan）不静默进启动流程，先弹三选一兜底：
  /// 移除 / 重新定位 / 取消。绝不自动删。
  Future<void> _selectGame(GameScanEntry e) async {
    final health = _entryHealth[e.key] ?? probeEntryHealth(e);
    if (health != EntryHealth.alive) {
      final removed = await _offerDeadEntryActions(e, health);
      if (removed) return; // 已移除或已取消，不进启动流程。
    }
    if (e.root.isEmpty || !Directory(e.root).existsSync()) {
      widget.onWarn('游戏目录已不存在：${e.root}');
      return;
    }
    // 版本管理里的条目 root 可能是「包内实例目录」（自包含整合包），
    // 直接当游戏根写回会把整体游戏目录指到单个实例上，别的整合包
    // 就从启动页消失了。一律还原成真正的 .minecraft 根。
    _store.minecraftDir = gameRootForDir(e.root);
    _store.selectedVersion = e.id;
    // 记下条目真实所属根（自包含整合包是包根），高亮与启动都按它精确匹配。
    _store.selectedRoot = e.root;
    _store.save();
    widget.onStoreChanged?.call();
    widget.onLog('已选择游戏：${versionFolderName(e)}（${e.root}）');
    await _refreshAll();
  }

  /// 死记录的兜底动作：返回 true 表示「已经处理/取消，不再继续选择」。
  ///
  /// 重新定位走 _relocateEntry：改 root 后 key 会变，显式删旧条目、把
  /// isStar/displayFolder/hidden 等手工字段复制到新 key，不留两条。
  Future<bool> _offerDeadEntryActions(
    GameScanEntry e,
    EntryHealth health,
  ) async {
    final why = health == EntryHealth.missing
        ? '这条记录的目录已不存在：${e.root}'
        : '这条记录找不到版本文件：${e.root}${Platform.pathSeparator}versions'
              '${Platform.pathSeparator}${e.id}${Platform.pathSeparator}${e.id}.json';
    // 移除会连带清掉该实例的自定义设置，先在弹窗里说清楚。
    final hasOverride =
        _store.peekOverride(e.id, root: e.root) != null &&
        !_store.versionIdInUse(e.id, root: e.root, excludingKey: e.key);
    final action = await _askDeadEntry(
      why,
      hasOverride ? '移除记录会一并清掉它的自定义设置（内存 / Java / 启动参数）。' : '',
    );
    if (!mounted || action == null || action == 'cancel') return true;
    if (action == 'remove') {
      await _removeGame(e, skipConfirm: true, packScope: false);
      return true;
    }
    // relocate：让用户选一个新目录，按 key 合并覆盖。
    String? picked;
    try {
      picked = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '重新定位到新的游戏目录',
      );
    } catch (e) {
      widget.onWarn('选择目录失败：$e');
      return true;
    }
    if (picked == null || picked.trim().isEmpty || !mounted) return true;
    _relocateEntry(e, picked.trim());
    return true;
  }

  /// 迁移动作对话框（三选一，自绘避免的平台差异）。
  Future<String?> _askDeadEntry(String why, [String note = '']) =>
      showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('这条记录指向的位置已失效'),
          content: Text('$why\n\n${note.isEmpty ? '' : '$note\n\n'}要怎么处理？'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'cancel'),
              child: const Text('取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, 'remove'),
              child: const Text('移除记录'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, 'relocate'),
              child: const Text('重新定位…'),
            ),
          ],
        ),
      );

  /// 把一条记录的 root 改到新目录：key 随 root 变化，显式迁移手工字段。
  ///
  /// 这是「重扫按 key 合并覆盖死记录」之外必须补的一步——重新定位换了
  /// root 就等于换了 key，不迁移会留下一条死记录 + 一条新记录。
  void _relocateEntry(GameScanEntry e, String newRoot) {
    final newEntry = GameScanEntry(
      key: gameKey(newRoot, e.id),
      root: newRoot,
      id: e.id,
      displayName: e.displayName,
      displayFolder: e.displayFolder,
      mcVersion: e.mcVersion,
      loader: e.loader,
      modsCount: e.modsCount,
      launchable: e.launchable,
      isolated: e.isolated,
      isStar: e.isStar,
      hidden: e.hidden,
    );
    setState(() {
      _store.gameLibrary.removeWhere((x) => x.key == e.key);
      final i = _store.gameLibrary.indexWhere((x) => x.key == newEntry.key);
      if (i >= 0) {
        // 目标 key 已存在（重定位到已收录的目录）：只把手工字段并进去。
        final old = _store.gameLibrary[i];
        _store.gameLibrary[i] = old.copyWith(
          isStar: old.isStar || newEntry.isStar,
          displayFolder: newEntry.displayFolder.isNotEmpty
              ? newEntry.displayFolder
              : old.displayFolder,
        );
      } else {
        _store.gameLibrary.add(newEntry);
      }
      _entryHealth.remove(e.key);
    });
    _store.save();
    widget.onLog('已把记录重新定位到：$newRoot（手工信息已保留）');
    unawaited(_runLibraryHealthCheck());
  }

  /// 从游戏库移除一行：只改列表，不删除磁盘上的任何文件。
  ///
  /// 侧栏把一个自包含整合包折叠成一行，所以 [packScope] 默认开启：点「移除」
  /// 会把包内所有版本记录一起去掉。否则删掉代表版本后，包里另一个版本立刻
  /// 顶上来，玩家看到的还是那一行，像「删了没反应」。
  /// 体检对单条死记录的处理要传 `packScope: false`。
  ///
  /// 同时连带清理这些实例的 overrides（内存 / Java / 启动前命令）。有自定义
  /// 设置时先问一句，避免静默丢配置。
  Future<void> _removeGame(
    GameScanEntry e, {
    bool skipConfirm = false,
    bool packScope = true,
  }) async {
    final isPack = packScope && isSelfContainedPackRoot(e.root);
    final affected = isPack
        ? _store.gameLibrary.where((x) => sameGameRoot(x.root, e.root)).toList()
        : <GameScanEntry>[e];
    final keys = affected.map((x) => x.key).toSet();
    final willDrop = affected.any(
      (x) =>
          _store.peekOverride(x.id, root: x.root) != null &&
          !_store.versionIdInUse(x.id, root: x.root, excludingKey: x.key),
    );
    if (willDrop && !skipConfirm) {
      final ok = await _confirm(
        '移除${isPack ? '这个整合包' : '这条记录'}？',
        '「${versionFolderName(e)}」'
            '${isPack ? '（含 ${affected.length} 个版本）' : ''}'
            '带有自定义设置（内存 / Java / 启动参数）。\n\n'
            '移除记录会把这些设置一并清掉；磁盘文件不动，重新扫描能找回版本，'
            '但设置找不回。\n\n要继续吗？',
      );
      if (!ok || !mounted) return;
    }
    setState(() {
      _store.gameLibrary.removeWhere((x) => keys.contains(x.key));
      _entryHealth.removeWhere((k, _) => keys.contains(k));
    });
    // 必须在记录真正删掉之后再清 override：versionIdInUse 看的是当前列表。
    var dropped = 0;
    for (final x in affected) {
      if (_store.dropOverrideIfUnused(x.id, root: x.root)) dropped++;
    }
    _store.save();
    widget.onLog(
      '已从版本管理列表移除：${versionFolderName(e)}'
      '${isPack ? '（整个整合包共 ${affected.length} 条记录）' : ''}'
      '（磁盘文件未改动${dropped > 0 ? '，$dropped 个实例的设置已一并清理' : ''}）',
    );
  }

  /// 体检提示条的「清理」：只删 missing（目录已不存在）的记录。
  ///
  /// 不碰 orphan——它的 root 还在，可能只是包改过名，删了更难找回；
  /// 更不碰 alive。overrides 按 `root|id` 存，所以只清「删掉之后没有任何
  /// 存活记录再用同一个键」的那些（见 dropOverrideIfUnused）。
  Future<void> _cleanMissingEntries() async {
    final missingKeys = _entryHealth.entries
        .where((e) => e.value == EntryHealth.missing)
        .map((e) => e.key)
        .toSet();
    if (missingKeys.isEmpty) return;
    final missingEntries = _store.gameLibrary
        .where((e) => missingKeys.contains(e.key))
        .toList();
    final orphanOverrides = missingEntries
        .where((e) => _store.peekOverride(e.id, root: e.root) != null)
        .where(
          (e) => !_store.gameLibrary.any(
            (o) =>
                o.key != e.key &&
                overrideKey(o.root, o.id) == overrideKey(e.root, e.id),
          ),
        )
        .length;
    final ok = await _confirm(
      '清理失效记录',
      '将移除 ${missingKeys.length} 条「目录已不存在」的记录（只从列表移除，不动磁盘文件）。\n\n'
          '这些记录里可能有多条同属一个整合包；侧栏折叠后只显示一行，'
          '所以实际清掉的条数会比看到的行数多。\n\n'
          '若外接盘/U 盘只是暂时没插，插回后点「复检」即可恢复显示；'
          '但若直接清理，isStar、显示名等手工信息会丢失。'
          '${orphanOverrides > 0 ? '\n\n其中 $orphanOverrides 个实例还留有自定义设置（内存 / Java / 启动参数），清理后会一并删除。' : ''}\n\n'
          '确定清理吗？',
    );
    if (!ok || !mounted) return;
    setState(() {
      _store.gameLibrary.removeWhere((e) => missingKeys.contains(e.key));
      _entryHealth.removeWhere((k, _) => missingKeys.contains(k));
    });
    // 必须在记录真正删掉之后再清 override：versionIdInUse 看的是当前列表。
    var dropped = 0;
    for (final e in missingEntries) {
      if (_store.dropOverrideIfUnused(e.id, root: e.root)) dropped++;
    }
    _store.save();
    widget.onLog(
      '已清理 ${missingKeys.length} 条目录不存在的记录（磁盘文件未改动'
      '${dropped > 0 ? '，$dropped 个实例的设置已一并清理' : ''}）',
    );
  }

  /// 收藏/取消收藏：置顶到「收藏夹」分组，写入 launcher.json。
  void _toggleGameStar(GameScanEntry e) {
    setState(() {
      final i = _store.gameLibrary.indexWhere((x) => x.key == e.key);
      if (i >= 0) _store.gameLibrary[i] = e.copyWith(isStar: !e.isStar);
    });
    _store.save();
    widget.onLog(
      e.isStar
          ? '已收藏游戏：${versionFolderName(e)}'
          : '已取消收藏：${versionFolderName(e)}',
    );
  }

  /// PCL 同款隐藏：版本目录放 `.pclignore` 文件，普通列表不再显示。
  /// 只标记磁盘标志文件 + 更新列表状态，不删任何游戏文件。
  void _toggleGameHidden(GameScanEntry e) {
    final p = pclIgnorePathOf(e);
    try {
      final f = File(p);
      if (e.hidden) {
        // 取消隐藏＝删掉标志文件。删不掉就会「点了没反应」，
        // 因为列表仍按标志文件判隐藏，所以必须复查。
        if (f.existsSync() && deleteFileVerified(p) == DeleteOutcome.blocked) {
          widget.onWarn(
            '取消隐藏失败：标志文件删不掉（$p），'
            '通常是安全软件拦截删除，请手动删除该文件',
          );
          return;
        }
      } else {
        f.parent.createSync(recursive: true);
        if (!f.existsSync()) f.writeAsStringSync('');
        // 写入也可能被拦：写不成功就不改状态，避免假成功。
        if (!f.existsSync()) {
          widget.onWarn('隐藏失败：无法写入标志文件 $p（可能被安全软件拦截）');
          return;
        }
      }
    } catch (err) {
      widget.onWarn('${e.hidden ? '取消隐藏' : '隐藏'}版本失败：$err');
      return;
    }
    final next = !e.hidden;
    setState(() {
      final i = _store.gameLibrary.indexWhere((x) => x.key == e.key);
      if (i >= 0) _store.gameLibrary[i] = e.copyWith(hidden: next);
    });
    _store.save();
    widget.onLog(
      next
          ? '已隐藏版本：${versionFolderName(e)}（在「隐藏」分组可恢复）'
          : '已取消隐藏：${versionFolderName(e)}',
    );
  }

  /// 在资源管理器中打开该版本的版本目录（不碰文件）。
  void _openGameFolder(GameScanEntry e) {
    LauncherTabState._openPath(versionDirOf(e));
  }

  /// 复制一份实例：整目录拷贝 + 重写版本 json 的 id / jar 文件名。
  ///
  /// 为什么不是简单改名：`versions/<id>` 是启动定位用的键，目录名、json 文件名、
  /// 原版 jar 名三者必须一致，否则复制出来的版本会「待补全」。
  /// natives* 是每次启动可重新解压的产物，logs/crash-reports 是排障垃圾，
  /// 都不复制；mods / saves / config / options.txt 全部保留（这才是复制的意义）。
  Future<void> _copyGame(GameScanEntry e) async {
    final src = versionDirOf(e);
    if (!Directory(src).existsSync()) {
      widget.onWarn('版本目录已不存在：$src');
      return;
    }
    final oldId = e.id;
    final ctl = TextEditingController(text: '${versionFolderName(e)}-副本');
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('复制版本', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 400,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: ctl,
                autofocus: true,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: '新版本文件夹名',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '复制该版本的版本目录（含版本隔离时其中的模组 / 配置 / 存档）；'
                'natives、日志、崩溃报告不复制。若模组与存档放在共享的游戏根目录，'
                '需自行手动复制。',
                style: TextStyle(fontSize: 11, height: 1.5),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctl.text.trim()),
            child: const Text('开始复制'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (name == null || name.isEmpty || !mounted) return;

    final safe = _sanitizeFolderName(name);
    if (safe.isEmpty) {
      widget.onWarn('名称不合法（不能包含 \\ / : * ? " < > |）');
      return;
    }
    final parent = Directory(src).parent.path;
    final sep = Platform.pathSeparator;
    final dst = '$parent$sep$safe';
    if (Directory(dst).existsSync()) {
      widget.onWarn('同目录已存在版本「$safe」，换个名字再试');
      return;
    }

    try {
      widget.onLog('正在复制 ${versionFolderName(e)} → $safe …');
      _copyDirSync(src, dst);
      _rekeyVersionDir(dst, oldId: oldId, newId: safe);
      _store.lastScanSignature = '';
      _store.lastScanEntries = [];
      await _refreshAll();
      widget.onLog('已复制版本：$safe（模组与存档已一并复制）');
    } catch (err) {
      // 复制到一半失败：清掉半成品，避免留下一个「待补全」的僵尸目录。
      // 删不掉也要说清楚——否则用户会以为目录已清、下次又看到一个空版本。
      if (Directory(dst).existsSync() &&
          deleteTreeVerified(dst) == DeleteOutcome.blocked) {
        widget.onWarn('复制失败，且半成品目录删不掉：$dst（请手动删除）');
      }
      widget.onWarn('复制版本失败：$err');
    }
  }

  /// 递归复制目录，跳过可再生成/纯排障的内容。
  void _copyDirSync(String from, String to) {
    final sep = Platform.pathSeparator;
    Directory(to).createSync(recursive: true);
    for (final ent in Directory(from).listSync(followLinks: false)) {
      final name = ent.path.split(sep).last;
      final lower = name.toLowerCase();
      if (ent is Directory &&
          (lower == 'natives' ||
              lower.startsWith('natives_') ||
              lower == 'logs' ||
              lower == 'crash-reports')) {
        continue;
      }
      final target = '$to$sep$name';
      if (ent is Directory) {
        _copyDirSync(ent.path, target);
      } else if (ent is File) {
        ent.copySync(target);
      }
    }
  }

  /// 把复制出来的目录改成「自己就是一个完整版本」：
  /// json 里的 id 改新名、json 文件名改新名、同名的原版 jar 也改名。
  void _rekeyVersionDir(
    String dir, {
    required String oldId,
    required String newId,
  }) {
    final sep = Platform.pathSeparator;
    final json = File('$dir$sep$oldId.json');
    if (json.existsSync()) {
      try {
        final raw = json.readAsStringSync();
        final obj = jsonDecode(raw);
        if (obj is Map) {
          final m = Map<String, dynamic>.from(obj);
          m['id'] = newId;
          // `jar` 显式指向自身时同步改；指向原版（加载器版本）时保持不动。
          if ((m['jar'] as String?) == oldId) m['jar'] = newId;
          File('$dir$sep$newId.json')
              .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(m));
          if (newId != oldId) deleteFileVerified(json.path);
        } else {
          json.renameSync('$dir$sep$newId.json');
        }
      } catch (_) {
        // json 解析失败也要保证文件名对：退化为纯改名。
        try {
          if (json.existsSync() && newId != oldId) {
            json.renameSync('$dir$sep$newId.json');
          }
        } catch (_) {}
      }
    }
    final jar = File('$dir$sep$oldId.jar');
    if (jar.existsSync()) {
      try {
        jar.renameSync('$dir$sep$newId.jar');
      } catch (_) {}
    }
  }

  String _sanitizeFolderName(String raw) {
    final s = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceAll(RegExp(r'[. ]+$'), '');
    // 版本 id 会进命令行与路径，长度收一下避免 Windows 路径超限。
    return s.length > 48 ? s.substring(0, 48).trim() : s;
  }

  /// 游戏目录体检：统计各子目录占用，并列出可安全清理的垃圾。
  /// 只清「可再生成 / 历史排障」内容，不碰存档、模组、配置。
  Future<void> _auditGameDir() async {
    final root = _store.minecraftDir.trim();
    if (root.isEmpty || !Directory(root).existsSync()) {
      widget.onWarn('当前游戏目录不存在：$root');
      return;
    }
    widget.onLog('正在统计磁盘占用（大目录需要几秒）…');
    GameDirAudit audit;
    List<CleanupItem> targets;
    try {
      audit = await auditGameDirInIsolate(root);
      targets = findCleanupTargets(root);
    } catch (e) {
      widget.onWarn('统计磁盘占用失败：$e');
      return;
    }
    if (!mounted) return;
    final c = McColors.of(context);
    final canFree = targets.fold<int>(0, (s, t) => s + t.bytes);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.cleaning_services_outlined, size: 19),
            SizedBox(width: 8),
            Text('游戏目录体检', style: TextStyle(fontSize: 15)),
          ],
        ),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                root,
                style: TextStyle(fontSize: 10.5, color: c.muted),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 10),
              Text(
                '合计 ${formatBytes(audit.totalBytes)} · ${audit.totalFiles} 个文件',
                style: TextStyle(fontSize: 12, color: c.text),
              ),
              const SizedBox(height: 8),
              for (final u in audit.usages)
                if (u.exists)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 76,
                          child: Text(
                            u.label,
                            style: TextStyle(fontSize: 11.5, color: c.text2),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            '${u.files} 个文件',
                            style: TextStyle(fontSize: 10.5, color: c.muted),
                          ),
                        ),
                        Text(
                          formatBytes(u.bytes),
                          style: TextStyle(fontSize: 11, color: c.text),
                        ),
                      ],
                    ),
                  ),
              const SizedBox(height: 10),
              Divider(height: 1, color: c.line2),
              const SizedBox(height: 8),
              if (targets.isEmpty)
                Text(
                  '没有可清理的垃圾文件',
                  style: TextStyle(fontSize: 11.5, color: c.grass),
                )
              else ...[
                Text(
                  '可清理 ${targets.length} 项，释放约 ${formatBytes(canFree)}',
                  style: TextStyle(fontSize: 11.5, color: c.gold),
                ),
                const SizedBox(height: 4),
                for (final t in targets.take(6))
                  Text(
                    '· ${t.label}（${formatBytes(t.bytes)}）— ${t.reason}',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                if (targets.length > 6)
                  Text(
                    '· …另有 ${targets.length - 6} 项',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('关闭'),
          ),
          if (targets.isNotEmpty)
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('清理'),
            ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final blocked = <String>[];
    final freed = cleanItems(targets, blockedOut: blocked);
    final done = targets.length - blocked.length;
    widget.onLog(
      '已清理 $done/${targets.length} 项，释放 ${formatBytes(freed)}'
      '${blocked.isNotEmpty ? '；${blocked.length} 项被系统拦截未删' : ''}',
    );
    if (blocked.isNotEmpty) {
      widget.onWarn(
        '有 ${blocked.length} 项删不掉：删除请求被系统静默拦截，'
        '通常是安全软件的文档保护所致。已改名隔离（.deleted- 前缀），'
        '关闭防护或重启后可手动清理。',
      );
    }
  }

  /// PCL 同款「改版本名」: 只改列表显示名，不动 `versions/<id>` 目录，
  /// 避免把启动定位用的 id 改坏。
  Future<void> _renameGame(GameScanEntry e) async {
    final ctl = TextEditingController(text: versionFolderName(e));
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('修改显示名', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: ctl,
                autofocus: true,
                decoration: const InputDecoration(
                  isDense: true,
                  labelText: '显示名',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                '只改版本列表里的名字，启动仍使用原来的版本 id，不会影响存档。',
                style: TextStyle(fontSize: 11, height: 1.5),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctl.text.trim()),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    ctl.dispose();
    if (name == null || name.isEmpty || !mounted) return;
    setState(() {
      final i = _store.gameLibrary.indexWhere((x) => x.key == e.key);
      if (i >= 0) _store.gameLibrary[i] = e.copyWith(displayFolder: name);
    });
    _store.save();
    widget.onLog('版本显示名已改为：$name');
  }

  /// 打包对话框里的包类型单选行（自绘，避开 RadioListTile 的 groupValue 弃用）。
  Widget _packModeTile({
    required bool selected,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final c = Theme.of(context).colorScheme;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        margin: const EdgeInsets.only(top: 6),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: selected ? c.primary : c.outlineVariant,
            width: selected ? 1.4 : 1,
          ),
          color: selected ? c.primary.withValues(alpha: 0.06) : null,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(
              selected
                  ? Icons.radio_button_checked
                  : Icons.radio_button_unchecked,
              size: 17,
              color: selected ? c.primary : c.outline,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF888888),
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 把一个游戏实例打包成整合包，支持两种形态：
  ///
  /// - **标准 mrpack**：只含 mods / 配置 / 资源，游戏本体由启动器按索引下载；
  /// - **完整包**：连 libraries / versions / assets 一起压缩，解压即玩。
  ///
  /// 资源目录按实例真实落点解析：版本目录下有对应子目录就用版本目录
  /// （版本隔离），否则回退 `.minecraft` 根目录。打包不改动原文件。
  Future<void> _packGameInstance(GameScanEntry e) async {
    final mcDir = e.root;
    if (mcDir.isEmpty || !Directory(mcDir).existsSync()) {
      widget.onWarn('游戏目录不存在：$mcDir');
      return;
    }
    final verDir = versionDirOf(e);
    if (!Directory(verDir).existsSync()) {
      widget.onWarn('版本目录已不存在：$verDir');
      return;
    }

    // 必须与「扫描模组 / 游戏实际加载」同一口径：只有版本目录下的子目录真实
    // 存在才算隔离。resourceDirForId 是「下载新资源」口径（版本目录在就隔离），
    // 用在打包上会误指向自包含整合包的空 versions/<id>/mods。
    final modsDir = resourceDirForPacking(mcDir, e.id, 'mods');
    final configDir = resourceDirForPacking(mcDir, e.id, 'config');
    final rpDir = resourceDirForPacking(mcDir, e.id, 'resourcepacks');
    final spDir = resourceDirForPacking(mcDir, e.id, 'shaderpacks');
    final savesDir = resourceDirForPacking(mcDir, e.id, 'saves');
    // 整合包数据目录（KubeJS 脚本 / Forge 默认配置 / 自定义 NPC / 枪械数据…）。
    // 这些是整合包的组成部分，不该因为用户没勾某个开关就丢掉——勾选框只管
    // 「可选内容」，而它们属于「包能不能用」。
    final extraDirs = <String, String>{};
    for (final sub in kInstancePackAutoDirs) {
      final p = resourceDirForPacking(mcDir, e.id, sub);
      if (p.isEmpty) continue;
      if (!Directory(p).existsSync()) continue;
      extraDirs[sub] = p;
    }
    final modCount = Directory(modsDir).existsSync()
        ? Directory(modsDir)
              .listSync(recursive: true)
              .whereType<File>()
              .where(
                (f) =>
                    f.path.toLowerCase().endsWith('.jar') ||
                    f.path.toLowerCase().endsWith('.jar.disabled'),
              )
              .length
        : 0;
    if (modCount == 0) {
      final sep = Platform.pathSeparator;
      final versionMods = '${versionDirOf(e)}${sep}mods';
      final globalMods = '$mcDir${sep}mods';
      widget.onWarn(
        '该实例没有可打包的 Mod。已检查：\n'
        '  版本隔离目录：$versionMods\n'
        '  游戏根目录  ：$globalMods\n'
        '若 Mod 装在其他位置，请先把 .jar 放进上述任一目录再打包。',
      );
      return;
    }

    // 包类型：标准 mrpack（分享用，体积小）/ 完整包（解压即玩，含游戏本体）。
    if (!mounted) return;
    var isFullPack = false;
    var includeConfig = true;
    var includeRp = false;
    var includeSp = false;
    var includeSaves = false;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('打包成整合包', style: TextStyle(fontSize: 15)),
          content: SizedBox(
            width: 470,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '实例：${versionFolderName(e)}\n'
                    'Mod：$modCount 个 · 来源：$modsDir',
                    style: const TextStyle(fontSize: 12, height: 1.5),
                  ),
                  const SizedBox(height: 10),
                  const Text(
                    '包类型',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  _packModeTile(
                    selected: !isFullPack,
                    title: '标准整合包（.mrpack，推荐分享）',
                    subtitle: '只含 Mod / 配置 / 资源，游戏本体由启动器按索引下载；体积几十 MB',
                    onTap: () => setDlg(() => isFullPack = false),
                  ),
                  _packModeTile(
                    selected: isFullPack,
                    title: '完整包（解压即玩，含游戏本体）',
                    subtitle:
                        '含 libraries / versions / assets，解压后指向即可玩；1~2 GB，耗时较久',
                    onTap: () => setDlg(() => isFullPack = true),
                  ),
                  const Divider(height: 20),
                  if (!isFullPack) ...[
                    const Text('一并包含：', style: TextStyle(fontSize: 12.5)),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: includeConfig,
                      onChanged: (v) =>
                          setDlg(() => includeConfig = v ?? false),
                      title: const Text(
                        '配置（config）',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: includeRp,
                      onChanged: (v) => setDlg(() => includeRp = v ?? false),
                      title: const Text(
                        '资源包（resourcepacks）',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                    CheckboxListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      value: includeSp,
                      onChanged: (v) => setDlg(() => includeSp = v ?? false),
                      title: const Text(
                        '光影（shaderpacks）',
                        style: TextStyle(fontSize: 12.5),
                      ),
                    ),
                  ],
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: includeSaves,
                    onChanged: (v) => setDlg(() => includeSaves = v ?? false),
                    title: const Text(
                      '存档（saves，含个人隐私，谨慎分享）',
                      style: TextStyle(fontSize: 12.5),
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    isFullPack
                        ? '完整包会自动排除日志、崩溃报告、截图、账号凭据与启动器私有配置。'
                        : '产物为标准 mrpack，可被本工具 / HMCL / PCL 等启动器直接安装。\n'
                              '自动携带整合包数据：'
                              '${extraDirs.keys.isEmpty ? '（本实例无）' : extraDirs.keys.join(' / ')}。',
                    style: const TextStyle(
                      fontSize: 11,
                      color: Color(0xFF888888),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('下一步'),
            ),
          ],
        ),
      ),
    );
    if (ok != true || !mounted) return;

    final safeName = versionFolderName(e)
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
    final out = await FilePicker.platform.saveFile(
      dialogTitle: isFullPack ? '保存完整包（解压即玩）' : '保存整合包',
      fileName: isFullPack ? '$safeName-完整包.zip' : '$safeName.mrpack',
      type: FileType.custom,
      allowedExtensions: isFullPack ? const ['zip'] : const ['mrpack', 'zip'],
    );
    if (out == null || out.isEmpty || !mounted) return;

    // 进度弹窗：用 ValueNotifier 驱动，进度回调只更新数值。
    final progress = ValueNotifier<String>('准备打包…');
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: const Text('正在打包整合包', style: TextStyle(fontSize: 15)),
          content: SizedBox(
            width: 320,
            child: ValueListenableBuilder<String>(
              valueListenable: progress,
              builder: (_, text, _) =>
                  Text(text, style: const TextStyle(fontSize: 12.5)),
            ),
          ),
        ),
      ),
    );

    // 标准包要把加载器具体版本写进索引：写 '*' 时安装器无法定位版本，
    // 本工具会直接抛「整合包需要 Minecraft *」，别的启动器也会装成空壳。
    var loaderVersion = '';
    if (!isFullPack) {
      progress.value = '正在识别加载器版本…';
      try {
        final insts = await scanInstancesInIsolate(
          mcDir,
          isolation: _store.versionIsolation,
        );
        for (final i in insts) {
          if (i.id == e.id) {
            loaderVersion = i.loaderVersion;
            break;
          }
        }
      } catch (_) {}
    }

    final res = isFullPack
        ? await exportFullInstancePack(
            instanceRoot: mcDir,
            outputPath: out,
            name: versionFolderName(e),
            includeSaves: includeSaves,
            readmeText:
                'MC 汉化启动器 · 完整整合包（解压即玩）\n'
                '================================\n'
                '实例：${versionFolderName(e)}\n'
                'Minecraft ${e.mcVersion} · ${e.loader}\n\n'
                '使用方法：\n'
                '1. 把整个压缩包解压到任意目录（路径建议不含特殊符号）。\n'
                '2. 用 PCL / HMCL / MC 汉化启动器，把「游戏目录」指向解压出来的文件夹。\n'
                '3. 直接启动即可，Mod 与配置都已就位。\n\n'
                '说明：已自动排除日志、崩溃报告、截图、账号凭据与启动器私有配置。\n'
                '${includeSaves ? '已包含存档（saves）。' : '未包含存档（saves）。'}',
            progressCb: (done, total, phase) {
              progress.value = '$phase（$done / $total）';
            },
          )
        : await exportGameInstancePack(
            modsDir: modsDir,
            outputPath: out,
            name: versionFolderName(e),
            packVersion: '1.0.0',
            mcVersion: e.mcVersion,
            loader: e.loader,
            loaderVersion: loaderVersion,
            configDir: configDir,
            resourcePacksDir: rpDir,
            shaderPacksDir: spDir,
            savesDir: savesDir,
            extraDirs: extraDirs,
            options: InstancePackOptions(
              includeConfig: includeConfig,
              includeResourcePacks: includeRp,
              includeShaderPacks: includeSp,
              includeSaves: includeSaves,
            ),
            progressCb: (done, total, phase) {
              progress.value = '$phase（$done / $total）';
            },
          );
    progress.dispose();
    if (mounted && Navigator.of(context).canPop()) {
      Navigator.pop(context);
    }
    if (!mounted) return;
    if (res.ok) {
      widget.onLog('整合包已导出：$out（${res.message}）');
      LauncherTabState._openPath(File(out).parent.path);
    } else {
      widget.onWarn(res.message);
    }
  }

  /// PCL 版本页「补全文件」入口：按文件列出缺失项，可全部补或单条重试。
  Future<void> _repairVersion(GameScanEntry e) async {
    final source = DownloadSource(
      useMirror: _store.downloadMirror == 'bmclapi',
    );
    var missing = collectMissingLaunchFiles(e.root, e.id);
    if (missing.isEmpty) {
      if (mounted) {
        await showDialog<void>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('依赖已完整', style: TextStyle(fontSize: 15)),
            content: Text(
              '${versionFolderName(e)} 的启动文件都在预期位置，无需补全。',
              style: const TextStyle(fontSize: 12.5),
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('知道了'),
              ),
            ],
          ),
        );
      }
      return;
    }

    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('补全文件', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${versionFolderName(e)} · 检查目录 ${e.root}',
                style: const TextStyle(fontSize: 11.5, height: 1.5),
              ),
              const SizedBox(height: 6),
              Text(
                '仅补缺失的启动依赖（库 / native / 客户端 jar / 资源索引）；'
                '只按文件是否存在判断，已损坏或版本不符的文件不会被补——'
                '这种情况请先删除该文件再点补全。Mod、存档、配置不在补全范围内。',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.5,
                  color: McColors.of(ctx).muted,
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 320),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < missing.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      missing[i].label,
                                      style: const TextStyle(fontSize: 12),
                                    ),
                                    Text(
                                      shortPath(missing[i].path, keep: 4),
                                      style: McColors.mono.copyWith(
                                        fontSize: 10.5,
                                        color: McColors.of(ctx).muted,
                                      ),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              TextButton(
                                onPressed:
                                    missing[i].url == null ||
                                        missing[i].url!.isEmpty
                                    ? null
                                    : () => Navigator.pop(ctx, '$i'),
                                child: const Text('单条重试'),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'all'),
            child: const Text('补全全部'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;

    setState(() {
      _preparing = true;
      _prepMsg = '补全 ${versionFolderName(e)} 的依赖…';
    });
    var fixed = 0;
    final errors = <String>[];
    try {
      if (choice == 'all') {
        // 走下载管理会话：同一批文件只下载一次，速度 / 分块 / 暂停 /
        // 单条重试在「下载管理」页可见；返回语义与 repairInstance 一致。
        final session = await DownloadManager.instance.repair(
          mcDir: e.root,
          versionId: e.id,
          files: List<MissingLaunchFile>.from(missing),
          source: source,
        );
        fixed = session.doneFiles;
        errors.addAll(
          session.items
              .where((it) => it.status == DownloadItemStatus.failed)
              .map((it) => '${it.label}：${it.error}'),
        );
      } else {
        final i = int.tryParse(choice);
        if (i != null && i >= 0 && i < missing.length) {
          final f = missing[i];
          if (f.url == null || f.url!.isEmpty) {
            errors.add('${f.label} 没有可用下载地址');
          } else {
            await fetchFile(
              source,
              f.url!,
              f.path,
              expectSize: f.size,
              hash: f.hash,
            );
            fixed = 1;
          }
        }
      }
      missing = collectMissingLaunchFiles(e.root, e.id);
    } catch (err) {
      errors.add('$err');
    } finally {
      if (mounted) setState(() => _preparing = false);
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('补全结果', style: TextStyle(fontSize: 15)),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '已处理 $fixed 个文件，仍有 ${missing.length} 个缺失。',
                style: const TextStyle(fontSize: 12.5),
              ),
              for (final err in errors.take(5))
                Text('· $err', style: const TextStyle(fontSize: 11.5)),
              if (missing.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    missing.take(5).map((f) => '· ${f.label}').join('\n'),
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  /// 真删磁盘：先弹二次确认警告，确认后把目录移到回收站（可恢复）。
  /// 与「移除」严格区分——这个动作不可通过重新扫描找回。
  ///
  /// 侧栏把一个自包含整合包折叠成一行，所以这里必须区分「只删这个版本」
  /// 和「删整个包」：旧实现永远只删 `<包根>/versions/<id>`，删完包根还在、
  /// 另一个版本顶上来，玩家会以为删了没生效。
  Future<void> _deleteGame(GameScanEntry e) async {
    final dir = versionDirOf(e);
    final isPack = isSelfContainedPackRoot(e.root);
    final packEntries = isPack
        ? _store.gameLibrary.where((x) => sameGameRoot(x.root, e.root)).toList()
        : <GameScanEntry>[e];
    final offerBoth = isPack && packEntries.length > 1;

    if (!Directory(dir).existsSync()) {
      widget.onWarn('版本目录已不存在：$dir');
      if (!mounted) return;
      // 包根也整个没了时，把包内所有记录一起清掉，别留半截。
      final gone = isPack && !Directory(e.root).existsSync()
          ? packEntries
          : <GameScanEntry>[e];
      final goneKeys = gone.map((x) => x.key).toSet();
      setState(() {
        _store.gameLibrary.removeWhere((x) => goneKeys.contains(x.key));
        _entryHealth.removeWhere((k, _) => goneKeys.contains(k));
      });
      for (final x in gone) {
        _store.dropOverrideIfUnused(x.id, root: x.root);
      }
      _store.save();
      return;
    }
    if (!mounted) return;

    final hasOverride = packEntries.any(
      (x) => _store.peekOverride(x.id, root: x.root) != null,
    );
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            const Icon(
              Icons.warning_amber_rounded,
              color: Colors.red,
              size: 20,
            ),
            const SizedBox(width: 8),
            Text('确认删除${isPack ? '整合包' : '版本'}？'),
          ],
        ),
        content: Text(
          offerBoth
              ? '「${versionFolderName(e)}」是自包含整合包，里面登记了 '
                    '${packEntries.length} 个版本：\n'
                    '${packEntries.map((x) => '· ${x.id}').join('\n')}\n\n'
                    '· 只删本版本 → 只移走\n  $dir\n'
                    '  包内其它版本仍在，列表里还会看到这个包。\n'
                    '· 删除整个整合包 → 移走\n  ${e.root}\n'
                    '  含全部版本、mods、存档、配置。\n\n'
                    '两者都进回收站，可手动恢复；重新扫描也能找回。'
                    '${hasOverride ? '\n· 相关实例的自定义设置（内存 / Java / 启动参数）会一并清掉' : ''}'
              : '将把${isPack ? '整个整合包' : '版本「${versionFolderName(e)}」'}'
                    '的目录移到回收站：\n${isPack ? e.root : dir}\n\n'
                    '· 该${isPack ? '包' : '版本'}的模组、存档、配置可能被一并删除\n'
                    '· 操作后需从回收站手动恢复，重新扫描也能找回\n'
                    '${hasOverride ? '· 该实例的自定义设置（内存 / Java / 启动参数）会一并清掉\n' : ''}'
                    '· 如果只想从列表去掉、保留文件，请点「移除」',
          style: const TextStyle(fontSize: 12.5, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          if (offerBoth)
            TextButton(
              onPressed: () => Navigator.of(ctx).pop('version'),
              child: const Text('只删本版本'),
            ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.of(ctx).pop(isPack ? 'pack' : 'version'),
            child: Text(isPack ? '删除整个整合包' : '移到回收站'),
          ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    final wholePack = choice == 'pack';
    final target = wholePack ? e.root : dir;
    final affected = wholePack ? packEntries : <GameScanEntry>[e];
    final keys = affected.map((x) => x.key).toSet();
    try {
      // PowerShell 调 VisualBasic 的 FileSystem，等价 PCL2 的 SendToRecycleBin：
      // 移到回收站而非永久删除，误删可恢复。路径里的单引号需双写转义。
      final psPath = target.replaceAll("'", "''");
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        "Add-Type -AssemblyName Microsoft.VisualBasic; "
            "[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory('$psPath',"
            "'OnlyErrorDialogs','SendToRecycleBin')",
      ]);
      if (result.exitCode != 0) {
        throw Exception(
          '${result.stderr}'.trim().isEmpty
              ? '退出码 ${result.exitCode}'
              : '${result.stderr}'.trim(),
        );
      }
      // SendToRecycleBin 也可能「返回成功但目录还在」（安全软件的文档保护
      // 会静默拦截），不复查就会把列表清空、磁盘却毫无变化。
      if (Directory(target).existsSync()) {
        widget.onWarn(
          '删除未生效：目录仍在 $target\n'
          '删除请求被系统静默拦截，通常是安全软件的文档保护所致。'
          '请关闭后重试，或手动删除该目录。',
        );
        return;
      }
      if (!mounted) return;
      setState(() {
        _store.gameLibrary.removeWhere((x) => keys.contains(x.key));
        _entryHealth.removeWhere((k, _) => keys.contains(k));
      });
      // 目录已进回收站：它独占的 override 也一并清掉（设置无法从回收站恢复）。
      for (final x in affected) {
        _store.dropOverrideIfUnused(x.id, root: x.root);
      }
      // 目录已删，扫描缓存失效，清空以免下次复用已删结果。
      _store.lastScanSignature = '';
      _store.lastScanEntries = [];
      _store.save();
      widget.onLog(
        wholePack
            ? '已删除整个整合包到回收站：${versionFolderName(e)}'
                  '（$target，共 ${packEntries.length} 个版本）'
            : '已删除版本到回收站：${versionFolderName(e)}（$target）',
      );
    } catch (err) {
      widget.onWarn('删除失败：$err');
    }
  }

  void _clearGameLibrary() {
    final n = _store.gameLibrary.length;
    setState(() => _store.gameLibrary = []);
    // 这里有意不清理 overrides：清空列表通常紧跟一次重新扫描，实例还在磁盘上，
    // 设置应当跟着回来。真正「删记录」的三条路径（移除/清理失效/删到回收站）
    // 才会连带清 override。
    // 清空后作废指纹缓存，保证再次扫描会真正重扫而不是立刻把条目加回来。
    _store.lastScanPath = '';
    _store.lastScanSignature = '';
    _store.lastScanEntries = [];
    _store.save();
    widget.onLog('已清空版本管理列表（$n 条，磁盘文件未改动）');
  }

  /// 一键迁移：扫描 PCL2 / PCL / 官方默认位置的游戏根，选一个直接切换。
  /// 复用现有 minecraftDir + scanInstances，不改 PCL 的任何文件。
  Future<void> _importFromPcl() async {
    final c = McColors.of(context);
    final roots = discoverPclGameRoots(preferred: _store.minecraftDir);
    if (!mounted) return;
    if (roots.isEmpty) {
      widget.onWarn(
        '没有找到可迁移的 PCL 游戏目录\n'
        '可点「选择目录」手动指定含 versions 文件夹的 .minecraft',
      );
      return;
    }
    if (roots.length == 1) {
      await _applyPclRoot(roots.first);
      return;
    }
    final picked = await showDialog<PclGameRoot>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('选择要迁移的游戏目录'),
        contentPadding: const EdgeInsets.fromLTRB(12, 12, 12, 20),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Text(
              '检测到 ${roots.length} 个游戏目录，选中后直接载入其全部版本与模组。',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
          ),
          const SizedBox(height: 4),
          ...roots.map(
            (r) => SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(r),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 5),
                child: Row(
                  children: [
                    Icon(Icons.folder_copy_outlined, size: 18, color: c.grass),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            r.label,
                            style: const TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '${r.path} · ${r.instanceCount} 个版本'
                            '${r.hasMods ? ' · 含 mods' : ''}',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11, color: c.muted),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    if (picked != null && mounted) await _applyPclRoot(picked);
  }

  Future<void> _applyPclRoot(PclGameRoot root) async {
    // 同上：PCL 的 LaunchFolderSelect 也可能被指到某个实例目录，先归一化
    // 回真正的游戏根，再写进配置。
    final gameRoot = gameRootForDir(root.path);
    _store.minecraftDir = gameRoot;
    _store.save();
    _store.selectedVersion = '';
    _store.selectedRoot = '';
    widget.onLog(
      '已从 ${root.label} 迁移游戏目录：$gameRoot'
      '（${root.instanceCount} 个版本）',
    );
    await _refreshAll();
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已载入 ${root.instanceCount} 个版本 · ${root.label}'),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  JavaInfo _manualJavaInfo(String path, String source) {
    final info = _javas.where((j) => j.path == path).toList();
    if (info.isNotEmpty) return info.first;
    return JavaInfo(
      path: path,
      version: '?',
      major: _requiredJava,
      arch: 'x86_64',
      vendor: '',
      home: File(path).parent.parent.path,
      source: source,
    );
  }

  Future<JavaInfo?> _resolveJava(InstanceInfo inst) async {
    final scope = _store.javaScopeFor(inst.id, root: inst.gameRoot);
    final override = _store.peekOverride(inst.id, root: inst.gameRoot);

    switch (scope) {
      case JavaScope.versionFolder:
        // 版本文件夹 Java：<mc>/versions/<id>/java/，现场探测（PCL 同款）。
        final found = await findJavaInVersionFolder(
          _store.minecraftDir,
          inst.id,
        );
        final usable = pickJava(
          found,
          _requiredJava,
          priorityPaths: _javaPriority,
          range: _javaRange,
        );
        if (usable != null) return usable;
        widget.onWarn(
          '该版本设置了「版本文件夹 Java」，但 '
          '${versionJavaDirFor(_store.minecraftDir, inst.id)} 里没有合适的 Java，'
          '已回退到自动选择。',
        );
        return pickJava(
          _javas,
          _requiredJava,
          priorityPaths: _javaPriority,
          range: _javaRange,
        );

      case JavaScope.versionIndependent:
        final manual = override?.javaPath ?? '';
        if (manual.isNotEmpty && File(manual).existsSync()) {
          return _manualJavaInfo(manual, '版本独立');
        }
        widget.onWarn('该版本设置了「版本独立 Java」，但路径为空或文件不存在，已回退到自动选择。');
        return pickJava(
          _javas,
          _requiredJava,
          priorityPaths: _javaPriority,
          range: _javaRange,
        );

      case JavaScope.global:
        if (_store.javaPath.isNotEmpty && File(_store.javaPath).existsSync()) {
          return _manualJavaInfo(_store.javaPath, '全局');
        }
        widget.onWarn('设置了「全局 Java」，但路径为空或文件不存在，已回退到自动选择。');
        return pickJava(
          _javas,
          _requiredJava,
          priorityPaths: _javaPriority,
          range: _javaRange,
        );

      case JavaScope.auto:
        // 兼容老行为：自动模式下若实例覆盖里有手工路径，仍尊重它。
        final manual = override?.javaPath ?? '';
        if (manual.isNotEmpty && File(manual).existsSync()) {
          return _manualJavaInfo(manual, '手动指定');
        }
        return pickJava(
          _javas,
          _requiredJava,
          priorityPaths: _javaPriority,
          range: _javaRange,
        );
    }
  }

  /// 顶栏「启动」与页内大按钮共用入口。
}
