// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherGameOps on LauncherTabState {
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
}
