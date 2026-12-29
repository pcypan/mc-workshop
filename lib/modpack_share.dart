part of 'modpack_tab.dart';

extension _ModpackShare on _ModpackTabState {
  /// 把当前游戏实例导出为可分享的 mrpack（含私有清单 + overrides）。
  Future<void> _exportShare() async {
    if (_mcDir.isEmpty || !Directory(_mcDir).existsSync()) {
      widget.onWarn('请先在「分享与增量更新」里设置有效的实例目录');
      return;
    }
    final problem = _workDirProblem();
    if (problem.isNotEmpty) {
      widget.onWarn(problem);
      return;
    }
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出整合包分享文件',
      fileName: 'shared_modpack.mrpack',
      type: FileType.custom,
      allowedExtensions: const ['mrpack', 'zip'],
    );
    if (out == null || out.isEmpty) return;
    _refreshUi(() => _sharingBusy = true);
    final res = exportModpack(
      ModpackExportConfig(
        sourceInstanceDir: _mcDir,
        outputPath: out,
        name: _info?.name ?? '共享整合包',
        packVersion: '1.0.0',
        mcVersion: _info?.mcVersion ?? '',
        loader: _info?.loader ?? '',
        mode: ModpackExportMode.share,
        includeConfig: _includeConfig,
      ),
    );
    if (mounted) _refreshUi(() => _sharingBusy = false);
    if (res.ok) {
      _refreshUi(() => _status = res.message);
      widget.onLog(res.message);
      StatsStore('${widget.cfg.dataDir}${Platform.pathSeparator}stats.json')
          .record(
            StatsEntry(
              time: DateTime.now(),
              mods: 0,
              keys: 0,
              translated: 0,
              glossaryHit: 0,
              durationMs: 0,
              source: 'modpack',
              detail: '导出分享包：${res.path}',
            ),
          );
    } else {
      widget.onWarn(res.message);
    }
  }

  /// 导出 Modrinth 上传包：先用本地 SHA1 反查 Modrinth，把托管 mod 转成
  /// files[].downloads（不进 zip），未托管/汉化过的留 overrides。
  ///
  /// 反查失败或超时不阻断导出——退化成"全部进 overrides"仍是标准可安装包。
  Future<void> _exportUpload() async {
    if (_mcDir.isEmpty || !Directory(_mcDir).existsSync()) {
      widget.onWarn('请先在「分享与增量更新」里设置有效的实例目录');
      return;
    }
    final problem = _workDirProblem();
    if (problem.isNotEmpty) {
      widget.onWarn(problem);
      return;
    }
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出 Modrinth 上传包',
      fileName: 'upload_modpack.mrpack',
      type: FileType.custom,
      allowedExtensions: const ['mrpack'],
    );
    if (out == null || out.isEmpty) return;
    _refreshUi(() {
      _sharingBusy = true;
      _status = '正在反查 Modrinth 托管信息…';
    });

    // 扫描本地 mod 的 SHA1，批量反查 Modrinth（单次 POST）。
    final localSha1 = <String, String>{};
    final modsDir = Directory('$_mcDir${Platform.pathSeparator}mods');
    if (modsDir.existsSync()) {
      for (final e in modsDir.listSync(recursive: true)) {
        if (e is! File) continue;
        if (!e.path.toLowerCase().endsWith('.jar')) continue;
        final rel = e.path
            .substring(modsDir.path.length)
            .replaceAll('\\', '/')
            .replaceAll(RegExp(r'^/'), '');
        try {
          localSha1[rel] = sha1.convert(e.readAsBytesSync()).toString();
        } catch (_) {}
      }
    }
    final identities = await lookupModrinthVersions(
      localSha1.values,
      fetchTitles: false, // 导出只需要下载链接，不必额外拉项目名。
    );
    final hosted = buildHostedMap(localSha1: localSha1, identities: identities);

    final res = exportModpack(
      ModpackExportConfig(
        sourceInstanceDir: _mcDir,
        outputPath: out,
        name: _info?.name ?? '整合包',
        packVersion: '1.0.0',
        mcVersion: _info?.mcVersion ?? '',
        loader: _info?.loader ?? '',
        mode: ModpackExportMode.modrinth,
        includeConfig: _includeConfig,
        hosted: hosted,
        description: '由 MC 汉化启动器导出的 Modrinth 整合包',
      ),
    );
    if (mounted) _refreshUi(() => _sharingBusy = false);
    if (res.ok) {
      _refreshUi(() => _status = res.message);
      widget.onLog(res.message);
    } else {
      widget.onWarn(res.message);
    }
  }

  /// 打开别人分享的包，读取清单并与本地 mods 目录比对。
  Future<void> _compareShare() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择要对比的整合包分享文件',
      type: FileType.custom,
      allowedExtensions: const ['mrpack', 'zip'],
    );
    final path = result?.files.single.path;
    if (path == null || path.isEmpty) return;
    final manifest = readShareManifest(path);
    if (manifest == null) {
      widget.onWarn('这个文件不是「MC 汉化启动器」导出的分享包，无法增量对比');
      return;
    }
    final modsDir = '$_mcDir${Platform.pathSeparator}mods';
    final local = buildShareManifest(modsDir);
    _refreshUi(() {
      _incomingZipPath = path;
      _incomingManifest = manifest;
      _localManifest = local;
      _shareDiff = diffManifests(local, manifest);
    });
    widget.onLog(
      '对比完成：${manifest.files.length} 个远端 mod，'
      '本地 ${local.files.length} 个，差异 ${diffManifests(local, manifest).totalChanges} 项',
    );
  }

  /// 只把新增/变更的 mod 从分享包装进本地，不动本地独有文件。
  Future<void> _applyIncrement() async {
    final zip = _incomingZipPath;
    final diff = _shareDiff;
    if (zip == null || diff == null || diff.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('应用增量更新'),
        content: Text(
          '将安装 ${diff.added.length} 个新增、${diff.changed.length} 个更新的 mod。\n'
          '本地独有的 ${diff.removed.length} 个 mod 不会被删除（避免误删）。\n\n'
          '确定继续吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    _refreshUi(() => _sharingBusy = true);
    final modsDir = '$_mcDir${Platform.pathSeparator}mods';
    final res = applyShareIncrement(
      zip,
      modsDir,
      diff,
      includeConfig: _includeConfig,
    );
    if (mounted) _refreshUi(() => _sharingBusy = false);
    if (res.ok) {
      _refreshUi(() {
        _status = res.message;
        _localManifest = buildShareManifest(modsDir);
        _shareDiff = _incomingManifest == null
            ? null
            : diffManifests(_localManifest!, _incomingManifest!);
      });
      widget.onLog(res.message);
    } else {
      widget.onWarn(res.message);
    }
  }
}
