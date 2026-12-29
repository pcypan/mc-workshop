// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 SkinTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'skin_tab.dart';

extension _SkinTabActions on SkinTabState {
  Future<void> _install(SkinEntry entry) => _run('安装皮肤', () async {
    await _lib.setCurrent(entry.id);
    widget.onLog('已启用皮肤：${entry.name}（下次启动进游戏生效）');
    _warnIfMismatch(entry);
    return refresh();
  });

  Future<void> _uninstall() => _run('卸载皮肤', () async {
    await _lib.setCurrent('');
    widget.onLog('已还原默认皮肤（下次启动生效）');
    return refresh();
  });

  Future<void> _delete(SkinEntry entry) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除皮肤'),
        content: Text(
          '确定删除「${entry.name}」？此操作不可撤销。${_lib.currentId == entry.id ? '\n该皮肤正在使用，删除后将还原默认。' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _run('删除皮肤', () async {
      await _lib.delete(entry.id);
      widget.onLog('已删除皮肤：${entry.name}');
      return refresh();
    });
  }

  /// 打开本地皮肤目录（`dataDir/skins`），用户可直接往里放 PNG。
  void _openSkinDir() {
    final path = _lib.rootDir;
    if (path.isEmpty) return;
    try {
      Directory(path).createSync(recursive: true);
      Process.start('explorer', [path]);
    } catch (_) {
      widget.onWarn('无法打开本地皮肤目录：$path');
    }
  }

  Future<void> _loadBuiltin() async {
    try {
      final list = await BuiltinSkinCatalog.load();
      if (mounted) setState(() => _builtin = list);
    } catch (e) {
      widget.onWarn('读取内置皮肤清单失败：$e');
    }
  }

  /// 打开内置皮肤的 3D 交互预览。
  ///
  /// 直接把 assets 里的 PNG 读出来交给预览页，不经过本地皮肤库——
  /// 这样「还没启用」的内置皮肤也能先看 3D 效果，用户不必先导入再预览。
  Future<void> _open3d({
    required String name,
    required String skinAssetPath,
    String? capeAssetPath,
    bool slim = false,
  }) async {
    try {
      await SkinPreviewPage.openBuiltin(
        context,
        name: name,
        skinAssetPath: skinAssetPath,
        capeAssetPath: capeAssetPath,
        slim: slim,
      );
    } catch (e) {
      widget.onWarn('打开 3D 预览失败：$e');
    }
  }

  void _openBuiltin3d(BuiltinSkin skin) {
    _open3d(
      name: skin.name,
      skinAssetPath: skin.assetPath,
      capeAssetPath: skin.cape.isEmpty ? null : skin.capeAssetPath,
      slim: skin.skinModel == SkinModel.slim,
    );
  }

  /// 打开本地皮肤的 3D 交互预览（用户自己导入的 PNG 走同一条链路）。
  Future<void> _openLocal3d(SkinEntry e) async {
    try {
      final sep = Platform.pathSeparator;
      final skinBytes = await File(_skinPath(e)).readAsBytes();
      Uint8List? capeBytes;
      if (e.capeFileName.isNotEmpty) {
        final capeFile = File('${_lib.rootDir}$sep${e.capeFileName}');
        if (await capeFile.exists()) {
          capeBytes = await capeFile.readAsBytes();
        }
      }
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => SkinPreviewPage(
            request: SkinPreviewRequest(
              name: e.name,
              skinPng: skinBytes,
              capePng: capeBytes,
              slim: e.model == SkinModel.slim,
            ),
          ),
        ),
      );
    } catch (err) {
      widget.onWarn('打开 3D 预览失败：$err');
    }
  }

  Future<void> _installBuiltin(BuiltinSkin skin) => _run('启用内置皮肤', () async {
    final entry = await BuiltinSkinCatalog.importInto(_lib, skin);
    await _lib.setCurrent(entry.id);
    widget.onLog('已启用内置皮肤：${entry.name}');
    _warnIfMismatch(entry);
    return refresh();
  });

  /// 打开「图片做皮肤」页：选图 → 转 64×64 → 保存并启用。
  Future<void> _openCraftPage() async {
    await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(
        builder: (_) => SkinCraftPage(
          cfg: widget.cfg,
          onLog: widget.onLog,
          onWarn: widget.onWarn,
          onSaved: refresh,
        ),
      ),
    );
    // 返回时刷新，确保「自制并启用」的皮肤立即出现在列表里。
    await refresh();
  }

  Future<void> _showDownloadDialog() async {
    final urlCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final nickCtrl = TextEditingController();
    int mode = 0; // 0 = 粘贴直链, 1 = 正版昵称
    final picked = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('下载皮肤'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    ChoiceChip(
                      label: const Text('图片直链'),
                      selected: mode == 0,
                      onSelected: (_) => setS(() => mode = 0),
                    ),
                    const SizedBox(width: 8),
                    ChoiceChip(
                      label: const Text('正版昵称'),
                      selected: mode == 1,
                      onSelected: (_) => setS(() => mode = 1),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                if (mode == 0) ...[
                  TextField(
                    controller: urlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'PNG 图片地址（http/https）',
                      hintText: '从 NameMC / 皮肤站复制的皮肤直链',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(
                      labelText: '名称（可选）',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ] else ...[
                  TextField(
                    controller: nickCtrl,
                    decoration: const InputDecoration(
                      labelText: '正版 Java 版玩家昵称',
                      hintText: '仅能取到当前在用皮肤，离线名查不到',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '读取 Mojang 公开皮肤数据，不涉及账号登录。皮肤版权归原作者，请勿冒用他人身份。',
                    style: TextStyle(fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('下载'),
            ),
          ],
        ),
      ),
    );
    if (picked != true) return;
    if (mode == 0) {
      await _downloadUrl(urlCtrl.text.trim(), nameCtrl.text.trim());
    } else {
      await _downloadByName(nickCtrl.text.trim());
    }
  }
}
