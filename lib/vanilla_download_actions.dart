// ignore_for_file: invalid_use_of_protected_member
part of 'vanilla_download_tab.dart';

extension _VanillaDownloadTabActions on _VanillaDownloadTabState {
  void _selectVersion(RemoteVersion v) {
    if (_busy || _loaderBusy) return;
    final changed = _picked?.id != v.id;
    setState(() {
      _picked = v;
      if (changed) {
        _loaderHints.clear();
        _loaderVersion = '';
        _status = '';
        _progress = null;
      }
    });
    if (changed) _ensureProbe(v);
  }

  void _ensureProbe(RemoteVersion v) {
    if (!widget.probeLoaders || _probedId == v.id) return;
    _probedId = v.id;
    _probeLoaderHints(v);
  }

  /// 进页面就先把 Forge / NeoForge 的推荐版本解析出来；解析失败只把状态
  /// 落回空串，不打扰用户。
  Future<void> _probeLoaderHints(RemoteVersion v) async {
    for (final kind in const [ModLoaderKind.forge, ModLoaderKind.neoForge]) {
      if (!mounted) return;
      setState(() => _loaderHints[kind] = '…');
      try {
        final ver = await resolveLoaderVersion(kind, v.id);
        if (!mounted || _picked?.id != v.id) return;
        setState(() => _loaderHints[kind] = ver ?? '');
      } catch (_) {
        if (!mounted || _picked?.id != v.id) return;
        setState(() => _loaderHints[kind] = '');
      }
    }
  }

  String _loaderLabel(ModLoaderKind k) => switch (k) {
    ModLoaderKind.forge => 'Forge',
    ModLoaderKind.neoForge => 'NeoForge',
    ModLoaderKind.fabric => 'Fabric',
    ModLoaderKind.quilt => 'Quilt',
  };

  /// 行尾状态：解析中 / 生成 / 已选版本（PCL 的灰字状态位）。
  String _loaderStatusText(ModLoaderKind kind) {
    if (_loaderKind == kind) {
      return _loaderVersion.isEmpty ? '已选择（自动最新）' : '已选择 · 点击更换';
    }
    final hint = _loaderHints[kind];
    if (hint == '…') return '获取中……';
    if (hint != null && hint.isNotEmpty) return hint;
    return '可以添加';
  }

  /// 打开加载器版本选择弹窗：默认自动最新，也可指定某个版本。
  Future<void> _pickLoaderVersion(ModLoaderKind kind) async {
    final v = _picked;
    if (v == null || _busy || _loaderBusy) return;
    final chosen = await showDialog<String>(
      context: context,
      builder: (_) => _LoaderVersionDialog(
        label: _loaderLabel(kind),
        mcVersion: v.id,
        selectedVersion: _loaderVersion,
        loadVersions: () =>
            widget.loaderVersionsFetcher?.call(kind, v.id) ??
            listLoaderVersions(kind, v.id),
      ),
    );
    if (chosen == null || !mounted || _picked?.id != v.id) return;
    setState(() {
      _loaderKind = kind;
      _optifineSelected = false;
      _loaderVersion = chosen;
    });
  }

  /// 点选加载器（再点一次回到纯原版）。
  void _chooseLoader(ModLoaderKind kind) {
    setState(() {
      _optifineSelected = false;
      if (_loaderKind == kind) {
        _loaderKind = null;
        _loaderVersion = '';
        return;
      }
      _loaderKind = kind;
      final hint = _loaderHints[kind];
      _loaderVersion = (hint != null && hint.isNotEmpty && hint != '…')
          ? hint
          : '';
    });
  }

  void _selectOptiFine() {
    setState(() {
      _optifineSelected = !_optifineSelected;
      if (_optifineSelected) {
        _loaderKind = null;
        _loaderVersion = '';
      }
    });
  }

  void _selectPure() {
    setState(() {
      _optifineSelected = false;
      _loaderKind = null;
      _loaderVersion = '';
    });
  }

  Future<void> _startDownload() async {
    final v = _picked;
    if (v == null) return;
    if (_optifineSelected) {
      await _installOptiFine();
      return;
    }
    final kind = _loaderKind;
    if (kind == null) {
      await _install(v);
      return;
    }
    // 有选加载器：先装原版，成功后自动接着装加载器（一次点完）。
    await _install(v, thenLoader: kind);
  }
}
