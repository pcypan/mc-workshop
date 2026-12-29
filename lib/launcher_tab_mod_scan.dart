// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherModScan on LauncherTabState {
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
    final dir = instanceModsDir(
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
}
