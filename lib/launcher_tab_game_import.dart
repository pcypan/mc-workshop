// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherGameImport on LauncherTabState {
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
}
