// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 LauncherTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'launcher_tab.dart';

extension _LauncherGameRepair on LauncherTabState {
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
}
