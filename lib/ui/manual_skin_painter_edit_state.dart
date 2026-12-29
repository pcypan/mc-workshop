// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _ManualSkinPainterPageState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterEditState on _ManualSkinPainterPageState {
  /// 载入披风底图到独立缓冲（不影响当前皮肤画布）。
  Future<void> _loadCape(Uint8List png) async {
    final buf = await decodeLayerPng(png, SkinEditLayer.cape);
    if (buf == null || !mounted) return;
    setState(() {
      _capePixels = buf;
      _origCapePixels = Uint8List.fromList(buf);
    });
    _refreshPreview();
  }

  /// 切换编辑图层（皮肤 / 披风）。[_pixels] 是指向活动缓冲的 getter，切换只改状态。
  void _switchLayer(SkinEditLayer to) {
    if (to == SkinEditLayer.cape && _capePixels == null) return;
    setState(() {
      _layer = to;
      _focus = null; // 披风没有皮肤的部位划分，回全图
      _undo.clear();
      _redo.clear();
      _historyUndoCache = null;
      _selectionMask = null;
      _selStart = null;
      _selEnd = null;
      _lassoPoints = [];
      _showOriginal = false;
      _zoom = 1.0;
      _pan = Offset.zero;
      _skinPalette = extractDominantColors(_displayPixels);
      _recomputeRecolorMask();
      // 3D 涂画只认皮肤：切图层时统一退出涂画模式，避免笔误落到别的层。
      _paint3d = false;
      _paint3dHit = null;
    });
    _view3dKey.currentState?.setPaintMode(false);
    _refreshPreview();
  }

  /// 重新编码预览；[only] 指定只重编码有改动的那一层，另一层复用缓存 PNG。
  /// 皮肤预览 = 全部可见绘制层自下而上合成（外层不出现在这里，仍是同一张 64×64）。
  Future<void> _refreshPreview({SkinEditLayer? only}) async {
    var sPng = _previewPng;
    var cPng = _capePreviewPng;
    if (only == null || only == SkinEditLayer.skin) {
      sPng = await encodeLayerPng(_skinComposite, SkinEditLayer.skin);
    }
    if (only == null || only == SkinEditLayer.cape) {
      cPng = _capePixels == null
          ? null
          : await encodeLayerPng(_capePixels!, SkinEditLayer.cape);
    }
    if (!mounted) return;
    setState(() {
      _previewPng = sPng;
      _capePreviewPng = cPng;
      _previewKey = 'p${DateTime.now().microsecondsSinceEpoch}';
    });
  }

  /// 抬笔/贴入后防抖刷新 3D 预览，只编码当前图层。
  void _schedulePreview() {
    _previewTimer?.cancel();
    _previewTimer = Timer(const Duration(milliseconds: 140), () {
      _refreshPreview(only: _layer);
    });
  }

  /// 自动保存草稿（防抖 500ms），并标记有未保存修改。
  ///
  /// 五期起：除合成图 `skin.png` 外，还把每层单独编码成 PNG，连同
  /// 名称 / 可见 / 锁定 / 不透明度 / 活动层下标一起落盘（见 SkinDraftStore）。
  void _scheduleDraftSave() {
    _dirty = true;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), () async {
      final skinPng = await _exportLayer(SkinEditLayer.skin, normalize: false);
      if (skinPng == null) return;
      final capePng = _capePixels == null
          ? null
          : await _exportLayer(SkinEditLayer.cape);
      final layerPngs = <SkinDraftLayer>[];
      for (final l in _skinLayers) {
        final png = await encodeLayerPng(l.pixels, SkinEditLayer.skin);
        if (png == null) {
          layerPngs.clear();
          break; // 任一层编码失败就退回「只有合成图」的老格式，绝不写半套
        }
        layerPngs.add(SkinDraftLayer(
          name: l.name,
          visible: l.visible,
          locked: l.locked,
          opacity: l.opacity,
          png: png,
        ));
      }
      final ok = await SkinDraftStore.save(
        skinPng: skinPng,
        capePng: capePng,
        slot: 'manual',
        layers: layerPngs.isEmpty ? null : layerPngs,
        activeLayer: _activeSkinLayer,
      );
      if (mounted && ok) {
        setState(() => _draftStatus =
            '草稿已自动保存 ${TimeOfDay.now().format(context)}'
            '（${_skinLayers.length} 层）');
      }
    });
  }

  /// 编辑发生后统一处理：刷新主色/换色掩码、安排预览与草稿。
  void _afterEdit({bool preview = true}) {
    _skinPalette = extractDominantColors(_displayPixels);
    _recomputeRecolorMask();
    _scheduleDraftSave();
    if (preview) _schedulePreview();
  }

  Future<void> _restoreDraft() async {
    final d = _draft;
    if (d == null) return;
    final skin = await decodeLayerPng(d.skinPng, SkinEditLayer.skin);
    if (skin == null || !mounted) return;
    final cape = d.capePng == null
        ? null
        : await decodeLayerPng(d.capePng!, SkinEditLayer.cape);
    // 五期：逐层解码还原层结构与属性；老草稿没有层信息就当单层。
    final restored = <SkinLayer>[];
    for (var i = 0; i < d.layers.length && i < kMaxSkinLayers; i++) {
      final dl = d.layers[i];
      final buf = await decodeLayerPng(dl.png, SkinEditLayer.skin);
      if (buf == null) {
        restored.clear();
        break;
      }
      restored.add(SkinLayer(
        id: 'L${i + 1}',
        name: dl.name,
        pixels: buf,
        visible: dl.visible,
        locked: dl.locked,
        opacity: dl.opacity,
      ));
    }
    if (!mounted) return;
    setState(() {
      if (restored.isNotEmpty) {
        _skinLayers = restored;
        _activeSkinLayer = d.activeLayer.clamp(0, restored.length - 1);
        _skinLayerSeq = restored.length;
      } else {
        _skinLayers = [SkinLayer(id: 'L1', name: '图层 1', pixels: skin)];
        _activeSkinLayer = 0;
        _skinLayerSeq = 1;
      }
      if (cape != null) _capePixels = cape;
      _undo.clear();
      _redo.clear();
      _historyUndoCache = null;
      _draft = null;
      _dirty = true;
      _showOriginal = false;
      _skinPalette = extractDominantColors(_displayPixels);
      _recomputeRecolorMask();
      _statusHint = '已恢复上次草稿（尚未保存到皮肤库）';
    });
    _refreshPreview();
  }

  Future<void> _loadInitial(Uint8List png) async {
    try {
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bd == null || !mounted) return;
      final src = bd.buffer.asUint8List();
      setState(() {
        // 源图可能不是 64×64（历史皮肤有 128×128 的高清版），最近邻缩到 64。
        for (var y = 0; y < 64; y++) {
          for (var x = 0; x < 64; x++) {
            final sx = (x * img.width ~/ 64).clamp(0, img.width - 1);
            final sy = (y * img.height ~/ 64).clamp(0, img.height - 1);
            final si = (sy * img.width + sx) * 4;
            final di = (y * 64 + x) * 4;
            _pixels[di] = src[si];
            _pixels[di + 1] = src[si + 1];
            _pixels[di + 2] = src[si + 2];
            _pixels[di + 3] = src[si + 3];
          }
        }
        _origSkinPixels = Uint8List.fromList(_pixels);
        _skinPalette = extractDominantColors(_pixels);
      });
      _refreshPreview();
    } catch (e) {
      widget.onWarn?.call('读取底图失败，已从空白开始：$e');
    }
  }

  // ===== 撤销 / 重做（五期：整栈快照，含层结构与活动层） =====

  _PaintSnapshot _captureSnapshot() => _PaintSnapshot(
        [for (final l in _skinLayers) l.copy()],
        _activeSkinLayer,
        _capePixels == null ? null : Uint8List.fromList(_capePixels!),
      );

  /// 把快照写回状态（深拷贝一层，保证快照可被重复使用）。
  void _applySnapshot(_PaintSnapshot s) {
    _skinLayers = [for (final l in s.skinLayers) l.copy()];
    final maxIdx = _skinLayers.isEmpty ? 0 : _skinLayers.length - 1;
    _activeSkinLayer = s.activeSkinLayer.clamp(0, maxIdx);
    _capePixels =
        s.capePixels == null ? null : Uint8List.fromList(s.capePixels!);
    _selectionMask = null;
    _shapeStart = null;
    _shapeEnd = null;
    _historyUndoCache = null;
    _skinPalette = extractDominantColors(_displayPixels);
    _recomputeRecolorMask();
  }

  void _pushUndo() {
    _undo.add(_captureSnapshot());
    if (_undo.length > _ManualSkinPainterPageState._undoLimit) _undo.removeAt(0);
    // 画了新的一笔，重做链就断了 —— 这是所有编辑器的通行约定。
    _redo.clear();
    _historyUndoCache = null;
  }

  void _undoStep() {
    if (_undo.isEmpty) return;
    setState(() {
      _showOriginal = false;
      _redo.add(_captureSnapshot());
      _applySnapshot(_undo.removeLast());
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview(only: _layer);
  }

  void _redoStep() {
    if (_redo.isEmpty) return;
    setState(() {
      _showOriginal = false;
      _undo.add(_captureSnapshot());
      _historyUndoCache = null;
      _applySnapshot(_redo.removeLast());
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview(only: _layer);
  }

  /// 历史缩略图列表：撤销栈（旧→新）+ 当前态。皮肤模式每张取该步的层合成图。
  List<Uint8List> get _historySnapshots {
    Uint8List capeOf(_PaintSnapshot s) =>
        Uint8List.fromList(s.capePixels ?? Uint8List(64 * 64 * 4));
    var cached = _historyUndoCache;
    if (cached == null) {
      cached = [
        for (final s in _undo)
          _layer == SkinEditLayer.cape
              ? capeOf(s)
              : compositeSkinLayers(s.skinLayers),
      ];
      _historyUndoCache = cached;
    }
    final cur = _layer == SkinEditLayer.cape
        ? Uint8List.fromList(_capePixels ?? Uint8List(64 * 64 * 4))
        : _skinComposite;
    return [...cached, cur];
  }

  /// 点历史缩略图回到某一步。
  void _restoreHistory(int i) {
    if (i >= _undo.length) return;
    setState(() {
      _showOriginal = false;
      _redo.add(_captureSnapshot());
      final target = _undo[i];
      _undo.removeRange(i, _undo.length);
      _historyUndoCache = null;
      _applySnapshot(target);
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview(only: _layer);
  }

  // ===== 五期：绘制图层操作 =====

  /// 活动层现在能否接收写入：锁定 / 隐藏的层一律拦住并提示。
  bool _ensureEditable() {
    if (_layer != SkinEditLayer.skin) return true;
    final l = _activeSkinLayerObj;
    if (l.locked) {
      widget.onWarn?.call('「${l.name}」已锁定，解锁后再编辑。');
      return false;
    }
    if (!l.visible) {
      widget.onWarn?.call('「${l.name}」已隐藏，先显示再编辑。');
      return false;
    }
    return true;
  }

  /// 静默版（拖动过程中每格都会问一次，不能刷提示）。
  bool get _activeLayerWritable =>
      _layer != SkinEditLayer.skin ||
      (_activeSkinLayerObj.visible && !_activeSkinLayerObj.locked);

  /// 图层结构/属性变化后统一收尾：标脏、存草稿、刷新合成预览。
  void _afterLayerChange({bool preview = true}) {
    _historyUndoCache = null;
    _dirty = true;
    _scheduleDraftSave();
    if (preview) _schedulePreview();
  }

  void _setActiveSkinLayer(int i) {
    if (i < 0 || i >= _skinLayers.length || i == _activeSkinLayer) return;
    setState(() {
      _activeSkinLayer = i;
      _selectionMask = null;
      _selStart = null;
      _selEnd = null;
      _lassoPoints = [];
      _shapeStart = null;
      _shapeEnd = null;
      _paint3dHit = null;
      _skinPalette = extractDominantColors(_displayPixels);
      _recomputeRecolorMask();
      _statusHint = '活动图层：${_skinLayers[i].name}';
    });
  }

  String _nextLayerName() {
    final used = _skinLayers.map((e) => e.name).toSet();
    var n = _skinLayers.length + 1;
    while (used.contains('图层 $n')) {
      n++;
    }
    return '图层 $n';
  }

  void _addSkinLayer() {
    if (_layer != SkinEditLayer.skin) {
      widget.onWarn?.call('请先切到皮肤层再新建图层。');
      return;
    }
    if (_skinLayers.length >= kMaxSkinLayers) {
      widget.onWarn?.call('最多 $kMaxSkinLayers 层，已到上限。');
      return;
    }
    _pushUndo();
    setState(() {
      _skinLayerSeq++;
      final layer = SkinLayer(
        id: 'L$_skinLayerSeq',
        name: _nextLayerName(),
        pixels: newLayerBuffer(),
      );
      final at = _activeSkinLayer + 1; // 插到活动层上方
      _skinLayers.insert(at, layer);
      _activeSkinLayer = at;
      _selectionMask = null;
      _statusHint = '已新建「${layer.name}」，接下来画的一笔只落在这一层';
    });
    _afterLayerChange();
  }

  void _deleteActiveSkinLayer() {
    if (_skinLayers.length <= 1) {
      widget.onWarn?.call('至少要保留一层。');
      return;
    }
    final removed = _skinLayers[_activeSkinLayer];
    _pushUndo();
    setState(() {
      _skinLayers.removeAt(_activeSkinLayer);
      if (_activeSkinLayer >= _skinLayers.length) {
        _activeSkinLayer = _skinLayers.length - 1;
      }
      _selectionMask = null;
      _statusHint = '已删除「${removed.name}」（可 Ctrl+Z 撤销）';
    });
    _afterLayerChange();
  }

  void _moveActiveSkinLayer(int delta) {
    final to = _activeSkinLayer + delta;
    if (to < 0 || to >= _skinLayers.length) return;
    _pushUndo();
    setState(() {
      final l = _skinLayers.removeAt(_activeSkinLayer);
      _skinLayers.insert(to, l);
      _activeSkinLayer = to;
      _statusHint = '已将「${l.name}」${delta > 0 ? '上移' : '下移'}';
    });
    _afterLayerChange();
  }

  void _mergeActiveLayerDown() {
    if (_activeSkinLayer == 0) {
      widget.onWarn?.call('最底层下面没有图层可合并。');
      return;
    }
    final top = _skinLayers[_activeSkinLayer];
    final below = _skinLayers[_activeSkinLayer - 1];
    _pushUndo();
    setState(() {
      final merged = mergeLayerPixels(below, top);
      below.pixels.setAll(0, merged);
      _skinLayers.removeAt(_activeSkinLayer);
      _activeSkinLayer -= 1;
      _selectionMask = null;
      _statusHint = '已把「${top.name}」合并到「${below.name}」';
    });
    _afterLayerChange();
  }

  void _toggleLayerVisible(int i) {
    if (i < 0 || i >= _skinLayers.length) return;
    _pushUndo();
    setState(() {
      final l = _skinLayers[i];
      l.visible = !l.visible;
      _statusHint = l.visible ? '已显示「${l.name}」' : '已隐藏「${l.name}」';
    });
    _afterLayerChange();
  }

  void _toggleLayerLocked(int i) {
    if (i < 0 || i >= _skinLayers.length) return;
    _pushUndo();
    setState(() {
      final l = _skinLayers[i];
      l.locked = !l.locked;
      _statusHint = l.locked ? '已锁定「${l.name}」' : '已解锁「${l.name}」';
    });
    _afterLayerChange();
  }

  void _setLayerOpacity(int i, double v, {bool pushUndo = false}) {
    if (i < 0 || i >= _skinLayers.length) return;
    if (pushUndo) _pushUndo();
    setState(() {
      _skinLayers[i].opacity = v.clamp(0.0, 1.0);
    });
    _dirty = true;
    _scheduleDraftSave();
    _schedulePreview();
  }
}
