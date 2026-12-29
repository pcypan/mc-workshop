// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _SkinEditorPageState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'skin_editor_page.dart';

extension _SkinEditorOps on _SkinEditorPageState {
  void _switchLayer(SkinEditLayer to) {
    if (to == SkinEditLayer.cape && _capePixels == null) {
      widget.onWarn?.call('当前皮肤没有披风，请先点「载入披风 PNG」。');
      return;
    }
    setState(() {
      _layer = to;
      _focus = null;
      _sourceColor = null;
      _undo.clear();
      _redo.clear();
      _showOriginal = false;
      final p = _pixels;
      if (p != null) _dominants = extractDominantColors(p);
      _recomputeMaskInSetState();
      _status = '当前编辑：${to.label}';
    });
  }

  // ===== 撤销 / 重做 =====
  void _pushUndo({bool includeCape = false}) {
    final p = _pixels;
    if (p == null) return;
    _undo.add(Uint8List.fromList(p));
    _undoCape.add(includeCape && _capePixels != null
        ? Uint8List.fromList(_capePixels!)
        : null);
    if (_undo.length > _SkinEditorPageState._undoLimit) {
      _undo.removeAt(0);
      if (_undoCape.isNotEmpty) _undoCape.removeAt(0);
    }
    _redo.clear();
    _redoCape.clear();
  }

  void _undoStep() {
    if (_undo.isEmpty || _pixels == null) return;
    setState(() {
      _showOriginal = false;
      _redo.add(Uint8List.fromList(_pixels!));
      final undoCape = _undoCape.isEmpty ? null : _undoCape.removeLast();
      _redoCape.add(undoCape != null && _capePixels != null
          ? Uint8List.fromList(_capePixels!)
          : null);
      _setActivePixels(Uint8List.fromList(_undo.removeLast()));
      if (undoCape != null) _capePixels = Uint8List.fromList(undoCape);
      _dominants = extractDominantColors(_pixels!);
      _recomputeMaskInSetState();
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  void _redoStep() {
    if (_redo.isEmpty || _pixels == null) return;
    setState(() {
      _showOriginal = false;
      _undo.add(Uint8List.fromList(_pixels!));
      final redoCape = _redoCape.isEmpty ? null : _redoCape.removeLast();
      _undoCape.add(redoCape != null && _capePixels != null
          ? Uint8List.fromList(_capePixels!)
          : null);
      _setActivePixels(Uint8List.fromList(_redo.removeLast()));
      if (redoCape != null) _capePixels = Uint8List.fromList(redoCape);
      _dominants = extractDominantColors(_pixels!);
      _recomputeMaskInSetState();
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  // ===== 换色 =====
  UvRect? get _bounds => _focus == null
      ? null
      : UvRect(_focus!.x, _focus!.y, _focus!.w, _focus!.h);

  /// 点击画布取色：作为换色源色。
  void _pickSource(int gx, int gy) {
    final p = _pixels;
    if (p == null) return;
    if (_showOriginal) {
      widget.onWarn?.call('当前显示原图（对比模式），关闭对比后再取色。');
      return;
    }
    final i = (gy * 64 + gx) * 4;
    if (p[i + 3] == 0) {
      widget.onWarn?.call('这个格是透明的，取不到颜色。');
      return;
    }
    setState(() {
      _showOriginal = false;
      _sourceColor = Color.fromARGB(255, p[i], p[i + 1], p[i + 2]);
      _recomputeMaskInSetState();
      _status = '已取源色，选目标颜色后点「应用换色」';
    });
  }

  /// 在 setState 内重算换色预览掩码。
  void _recomputeMaskInSetState() {
    final p = _pixels;
    final src = _sourceColor;
    if (p == null || src == null || _showOriginal) {
      _recolorMask = null;
      _recolorCount = 0;
      return;
    }
    final m = recolorMatchMask(
      p,
      source: src,
      hueTolerance: _hueTolerance,
      saturationTolerance: _saturationTolerance,
      bounds: _limitToRegion ? _bounds : null,
    );
    _recolorMask = m;
    _recolorCount = countMask(m);
  }

  void _applyRecolor() {
    final p = _pixels;
    final src = _sourceColor;
    if (p == null || src == null) {
      widget.onWarn?.call('请先在画布上点一下要改的颜色（取源色）。');
      return;
    }
    final linkCape = _linkCapeRecolor &&
        _layer == SkinEditLayer.skin &&
        _capePixels != null;
    _pushUndo(includeCape: linkCape);
    final changed = recolorFamily(
      p,
      source: src,
      target: _targetColor,
      hueTolerance: _hueTolerance,
      saturationTolerance: _saturationTolerance,
      bounds: _limitToRegion ? _bounds : null,
    );
    var capeChanged = 0;
    if (linkCape) {
      capeChanged = recolorFamily(
        _capePixels!,
        source: src,
        target: _targetColor,
        hueTolerance: _hueTolerance,
        saturationTolerance: _saturationTolerance,
      );
    }
    setState(() {
      _dominants = extractDominantColors(p);
      _recomputeMaskInSetState();
      _status = changed == 0
          ? '没有匹配的像素：试试放宽色相容差，或关掉「只换当前部位」'
          : '已换色 $changed 格（${_layer.label}'
              '${_limitToRegion && _focus != null ? ' · ${_focus!.name}' : ''}）'
              '${linkCape ? ' · 披风联动换色 $capeChanged 格' : ''}';
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  /// 精确替换：只换与源色完全相同的格，不走色系容差。
  void _applyExactReplace() {
    final p = _pixels;
    final src = _sourceColor;
    if (p == null || src == null) {
      widget.onWarn?.call('请先取源色。');
      return;
    }
    final linkCape = _linkCapeRecolor &&
        _layer == SkinEditLayer.skin &&
        _capePixels != null;
    _pushUndo(includeCape: linkCape);
    final changed = replaceColor(
      p,
      from: src,
      to: _targetColor,
      bounds: _limitToRegion ? _bounds : null,
    );
    final capeChanged = linkCape
        ? replaceColor(_capePixels!, from: src, to: _targetColor)
        : 0;
    setState(() {
      _dominants = extractDominantColors(p);
      _recomputeMaskInSetState();
      _status = changed == 0 && capeChanged == 0
          ? '没有与源色完全相同的像素'
          : '已精确替换 $changed 格'
              '${linkCape ? ' · 披风 $capeChanged 格' : ''}';
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  void _toggleCompare() {
    if (_layer == SkinEditLayer.skin && _origSkinPixels == null) return;
    if (_layer == SkinEditLayer.cape && _origCapePixels == null) return;
    setState(() {
      _showOriginal = !_showOriginal;
      _recomputeMaskInSetState();
      _status = _showOriginal ? '正在显示原图（对比模式，只读）' : '已回到当前编辑结果';
    });
  }

  /// 历史快照：撤销栈（旧→新）+ 当前态。
  List<Uint8List> get _historySnapshots => [
        ..._undo,
        if (_pixels != null) Uint8List.fromList(_pixels!),
      ];

  /// 点历史缩略图回到那一步（末尾当前态无需操作）。
  void _restoreHistory(int i) {
    if (i >= _undo.length || _pixels == null) return;
    setState(() {
      _showOriginal = false;
      _redo.add(Uint8List.fromList(_pixels!));
      _redoCape.add(null);
      final target = Uint8List.fromList(_undo[i]);
      _undo.removeRange(i, _undo.length);
      if (_undoCape.length > i) _undoCape.removeRange(i, _undoCape.length);
      _setActivePixels(target);
      _dominants = extractDominantColors(_pixels!);
      _recomputeMaskInSetState();
      _status = '已回到历史第 ${i + 1} 步';
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  /// 去手动绘制页微调，返回后把结果载回本页（保留继续换色/导出的能力）。
  Future<void> _openManualPolish() async {
    if (_busy || _skinPixels == null) return;
    final sPng = await _exportLayer(SkinEditLayer.skin);
    if (sPng == null || !mounted) return;
    final cPng = _capePixels == null ? null : await _exportLayer(SkinEditLayer.cape);
    if (!mounted) return;
    final result = await Navigator.of(context).push<ManualPaintResult>(
      MaterialPageRoute<ManualPaintResult>(
        fullscreenDialog: true,
        builder: (_) => ManualSkinPainterPage(
          initialPng: sPng,
          initialCapePng: cPng,
          initialModel: _model,
          title: '手绘微调',
          onWarn: widget.onWarn,
        ),
      ),
    );
    if (result == null || !mounted) return;
    final skin = await decodeLayerPng(result.png, SkinEditLayer.skin);
    final cape = result.capePng == null
        ? null
        : await decodeLayerPng(result.capePng!, SkinEditLayer.cape);
    if (!mounted) return;
    _pushUndo();
    setState(() {
      if (skin != null) _skinPixels = skin;
      _capePixels = cape;
      _showOriginal = false;
      if (_layer == SkinEditLayer.cape && _capePixels == null) {
        _layer = SkinEditLayer.skin;
      }
      _dominants = extractDominantColors(_pixels!);
      _recomputeMaskInSetState();
      _status = '已应用手绘微调${cape != null ? '（含披风）' : ''}';
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview();
  }

  // ===== 实时预览 / 导出 =====
  Future<void> _refreshPreview() async {
    final s = _skinPixels;
    final cp = _capePixels;
    final sPng = s == null ? null : await encodeLayerPng(s, SkinEditLayer.skin);
    final cPng =
        cp == null ? null : await encodeLayerPng(cp, SkinEditLayer.cape);
    if (!mounted) return;
    setState(() {
      _previewPng = sPng;
      _capePreviewPng = cPng;
      _previewKey = 'p${DateTime.now().microsecondsSinceEpoch}';
    });
  }

  Future<Uint8List?> _exportLayer(SkinEditLayer layer) async {
    final b = layer == SkinEditLayer.cape ? _capePixels : _skinPixels;
    if (b == null) return null;
    return encodeLayerPng(b, layer);
  }

  Future<void> _useIt() async {
    if (_busy) return;
    _dirty = false;
    _draftTimer?.cancel();
    unawaited(SkinDraftStore.clear(slot: 'editor'));
    final png = await _exportLayer(SkinEditLayer.skin);
    if (png == null || !mounted) return;
    final capePng = _capePixels == null
        ? null
        : await _exportLayer(SkinEditLayer.cape);
    if (!mounted) return;
    Navigator.of(context).pop(SkinEditResult(
      png,
      name: _skinName.trim().isEmpty ? '编辑皮肤' : _skinName.trim(),
      capePng: capePng,
      model: _model,
    ));
  }
}
