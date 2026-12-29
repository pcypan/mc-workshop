// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _SkinEditorPageState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'skin_editor_page.dart';

extension _SkinEditorIo on _SkinEditorPageState {
  void _scheduleDraftSave() {
    _dirty = true;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), () async {
      final s = await _exportLayer(SkinEditLayer.skin);
      if (s == null) return;
      final c = _capePixels == null ? null : await _exportLayer(SkinEditLayer.cape);
      final ok = await SkinDraftStore.save(
          skinPng: s, capePng: c, slot: 'editor');
      if (mounted && ok) setState(() => _draftStatus = '草稿已自动保存');
    });
  }

  Future<void> _restoreDraft() async {
    final d = _draft;
    if (d == null) return;
    final skin = await decodeLayerPng(d.skinPng, SkinEditLayer.skin);
    if (skin == null || !mounted) return;
    final cape = d.capePng == null
        ? null
        : await decodeLayerPng(d.capePng!, SkinEditLayer.cape);
    if (!mounted) return;
    setState(() {
      _skinPixels = skin;
      _capePixels = cape;
      _layer = SkinEditLayer.skin;
      _undo.clear();
      _redo.clear();
      _undoCape.clear();
      _redoCape.clear();
      _draft = null;
      _dirty = true;
      _sourceColor = null;
      _focus = null;
      _showOriginal = false;
      _dominants = extractDominantColors(skin);
      _recomputeMaskInSetState();
      _status = '已恢复上次换色草稿（尚未应用回生成器）';
    });
    _refreshPreview();
  }

  Future<void> _handleBack(bool didPop, Object? result) async {
    if (didPop) return;
    await _leaveEditor(null);
  }

  /// 离开编辑器并回传导航目标；有未应用修改时先确认，避免直接丢掉换色结果。
  Future<void> _leaveEditor(SkinEditResult? result) async {
    if (_dirty) {
      final leave = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('还有未应用的修改'),
          content: const Text('直接离开会丢失当前换色结果；草稿已自动暂存，下次打开空白编辑器可恢复。'),
          actions: [
            TextButton(
              key: const Key('skin_edit_leave_cancel'),
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('继续编辑'),
            ),
            TextButton(
              key: const Key('skin_edit_leave_confirm'),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('放弃修改并离开'),
            ),
          ],
        ),
      );
      if (leave != true || !mounted) return;
      setState(() => _dirty = false);
    }
    if (mounted) Navigator.of(context).pop(result);
  }

  Future<void> _loadLibrary() async {
    try {
      await _library.load();
      if (!mounted) return;
      setState(() => _entries = _library.entries);
    } catch (e) {
      widget.onWarn?.call('读取皮肤库失败：$e');
    }
  }

  /// PNG 字节 → 指定层的 64×64 缓冲（披风只填前 32 行）。
  Future<void> _decodeInto(Uint8List png,
      {required SkinEditLayer layer, bool currentOnly = false}) async {
    setState(() => _busy = true);
    try {
      final out = await decodeLayerPng(png, layer);
      if (out == null || !mounted) return;
      setState(() {
        if (layer == SkinEditLayer.cape) {
          _capePixels = out;
          _origCapePixels = Uint8List.fromList(out);
        } else {
          _skinPixels = out;
          _origSkinPixels = Uint8List.fromList(out);
        }
        _undo.clear();
        _redo.clear();
        _focus = null;
        _sourceColor = null;
        _layer = layer;
        _showOriginal = false;
        _dominants = extractDominantColors(out);
        _recomputeMaskInSetState();
        if (currentOnly) {
          _status = '已载入当前皮肤，可点画布取色后换色';
        }
      });
      await _refreshPreview();
    } catch (e) {
      widget.onWarn?.call('解码皮肤失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 从皮肤库载入一条；带披风则一并载入。
  Future<void> _loadEntry(SkinEntry e) async {
    final file =
        File('${_library.rootDir}${Platform.pathSeparator}${e.fileName}');
    if (!file.existsSync()) {
      widget.onWarn?.call('皮肤文件不存在：${e.fileName}');
      return;
    }
    setState(() {
      _selectedEntry = e;
      _skinName = e.name;
      _model = e.model;
    });
    await _decodeInto(await file.readAsBytes(), layer: SkinEditLayer.skin);
    if (e.capeFileName.isNotEmpty) {
      final capeFile =
          File('${_library.rootDir}${Platform.pathSeparator}${e.capeFileName}');
      if (capeFile.existsSync()) {
        await _decodeInto(await capeFile.readAsBytes(),
            layer: SkinEditLayer.cape);
      }
    } else if (mounted) {
      setState(() {
        _capePixels = null;
        _origCapePixels = null;
        _capePreviewPng = null;
        _layer = SkinEditLayer.skin;
        _sourceColor = null;
        _showOriginal = false;
        _recomputeMaskInSetState();
      });
    }
    if (mounted) {
      final withCape = e.capeFileName.isNotEmpty && _capePixels != null;
      setState(() =>
          _status = '已载入「${e.name}」${withCape ? '（含披风）' : ''}');
    }
  }

  /// 从单个 PNG 载入皮肤，或单独追加一张披风。
  Future<void> _pickFromFolder({bool cape = false}) async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['png'],
      allowMultiple: false,
      dialogTitle: cape ? '选择披风 PNG（64×32）' : '选择皮肤 PNG',
    );
    final path = res?.files.single.path;
    if (path == null) return;
    final file = File(path);
    if (!file.existsSync()) return;
    if (!cape) {
      setState(() {
        _selectedEntry = null;
        _skinName = file.uri.pathSegments.last.replaceFirst(RegExp(r'\.png$'), '');
      });
    }
    final layer = cape ? SkinEditLayer.cape : SkinEditLayer.skin;
    await _decodeInto(await file.readAsBytes(), layer: layer);
    if (mounted) {
      setState(() => _status = cape
          ? '已载入披风：${file.uri.pathSegments.last}'
          : '已载入本地文件：${file.uri.pathSegments.last}');
    }
  }
}
