// ignore_for_file: invalid_use_of_protected_member
part of 'pack_share_tab.dart';

extension _PackShareShare on _PackShareTabState {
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
    final modsDir = _modsDir;
    final local = buildShareManifest(
      modsDir,
      name: _instanceName,
      mcVersion: _mcVersion,
      loader: _loader,
    );
    final diff = diffManifests(local, manifest);
    if (!mounted) return;
    setState(() {
      _incomingZipPath = path;
      _incomingManifest = manifest;
      _shareDiff = diff;
    });
    widget.onLog(
      '对比完成：${manifest.files.length} 个远端 mod，'
      '本地 ${local.files.length} 个，差异 ${diff.totalChanges} 项',
    );
  }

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
    setState(() => _sharingBusy = true);
    final modsDir = _modsDir;
    final res = applyShareIncrement(
      zip,
      modsDir,
      diff,
      includeConfig: _includeConfig,
    );
    if (!mounted) return;
    if (res.ok) {
      final local = buildShareManifest(
        modsDir,
        name: _instanceName,
        mcVersion: _mcVersion,
        loader: _loader,
      );
      final incoming = _incomingManifest;
      setState(() {
        _sharingBusy = false;
        _lastOk = true;
        _status = res.message;
        _shareDiff = incoming == null ? null : diffManifests(local, incoming);
        _modCount = _countMods(_mcDir, _gameRoot);
      });
      widget.onLog(res.message);
    } else {
      setState(() {
        _sharingBusy = false;
        _lastOk = false;
        _status = res.message;
      });
      widget.onWarn(res.message);
    }
  }

  void _resetCompare() {
    setState(() {
      _incomingManifest = null;
      _incomingZipPath = null;
      _shareDiff = null;
    });
  }
}
