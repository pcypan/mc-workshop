// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _ManualSkinPainterPageState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterSaveOps on _ManualSkinPainterPageState {
  // ===== 导出 =====

  /// [normalize] 只对皮肤层生效：合成后把内层透明/半透明像素补成不透明
  /// （Java 版内层不允许透明，否则游戏里会出现占位色），外层保留透明与半透明。
  Future<Uint8List?> _exportLayer(SkinEditLayer layer,
      {bool normalize = true}) async {
    if (layer == SkinEditLayer.cape) {
      final buffer = _capePixels;
      return buffer == null ? null : encodeLayerPng(buffer, layer);
    }
    final buffer = normalize ? _skinExportBuffer : _skinComposite;
    return encodeLayerPng(buffer, layer);
  }

  Future<void> _save({bool thenRecolor = false}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      // 导出 = 全部可见层合成 + 内层不透明归一；不再需要先把 _pixels 存回。
      final png = await _exportLayer(SkinEditLayer.skin);
      if (png == null || !mounted) return;
      final capePng = _capePixels == null
          ? null
          : await _exportLayer(SkinEditLayer.cape);
      if (!mounted) return;
      _dirty = false;
      _draftTimer?.cancel();
      _previewTimer?.cancel();
      unawaited(SkinDraftStore.clear(slot: 'manual'));
      Navigator.of(context)
          .pop(ManualPaintResult(png, capePng: capePng, openRecolor: thenRecolor));
    } catch (e) {
      widget.onWarn?.call('导出失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 有未保存修改时返回上一页先弹确认框。
  Future<void> _handleBack(bool didPop, Object? result) async {
    if (didPop) return;
    if (!_dirty) {
      if (mounted) Navigator.of(context).pop();
      return;
    }
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('还有未保存的修改'),
        content: const Text('直接离开会丢失当前绘制结果；草稿已自动暂存，下次打开可从空白画布恢复。'),
        actions: [
          TextButton(
            key: const Key('manual_leave_cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('继续编辑'),
          ),
          TextButton(
            key: const Key('manual_leave_confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('放弃修改并离开'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) {
      setState(() => _dirty = false);
      Navigator.of(context).pop();
    }
  }

  // ===== 换色面板（按色系替换） =====

  void _recomputeRecolorMask() {
    final src = _recolorSrc;
    final p = _pixels;
    if (!_recolorPanelOpen || _showOriginal) {
      _recolorMask = null;
      _recolorCount = 0;
      return;
    }
    final bounds = _recolorLimitFocus ? _viewBounds : null;
    final m = recolorMatchMask(
      p,
      source: src,
      hueTolerance: _recolorHue,
      saturationTolerance: _recolorSat,
      bounds: bounds,
    );
    _recolorMask = m;
    _recolorCount = countMask(m);
  }

  void _applyRecolorPanel() {
    if (_showOriginal) {
      widget.onWarn?.call('对比原图中，关闭对比后再替换。');
      return;
    }
    if (!_ensureEditable()) return;
    _pushUndo();
    final changed = recolorFamily(
      _pixels,
      source: _recolorSrc,
      target: _recolorDst,
      hueTolerance: _recolorHue,
      saturationTolerance: _recolorSat,
      bounds: _recolorLimitFocus ? _viewBounds : null,
    );
    setState(() {
      _dominantsRefresh();
      _recomputeRecolorMask();
      _statusHint = changed == 0
          ? '没有匹配的像素：放宽色相容差或关闭「限当前视图」'
          : '已按色系替换 $changed 格';
      _afterEdit(preview: false);
    });
    _refreshPreview(only: _layer);
  }

  void _dominantsRefresh() {
    _skinPalette = extractDominantColors(_displayPixels);
  }

  /// 精确替换整图某色（不走容差）。
  void _applyExactReplace() {
    if (_showOriginal) return;
    if (!_ensureEditable()) return;
    _pushUndo();
    final changed = replaceColor(
      _pixels,
      from: _recolorSrc,
      to: _recolorDst,
      bounds: _recolorLimitFocus ? _viewBounds : null,
    );
    setState(() {
      _recomputeRecolorMask();
      _statusHint = changed == 0
          ? '没有与源色完全相同的像素'
          : '已精确替换 $changed 格';
      _afterEdit(preview: false);
    });
    _refreshPreview(only: _layer);
  }

  // ===== 二期②：按当前色一键换整图色系 =====

  /// 手绘页最顺手的标准动作：把画笔当前色（作为源色系）在**整张图**上按色系
  /// 换成第二色，保留明暗层次；可撤销、可刷新主色板与预览。容差沿用
  /// 「按色系替换」面板里的色相/饱和容差（面板收起也生效）。
  void _quickRecolorFamily() {
    if (_showOriginal) {
      widget.onWarn?.call('对比原图中，关闭对比后再替换。');
      return;
    }
    if (!_ensureEditable()) return;
    _pushUndo();
    final changed = recolorFamily(
      _pixels,
      source: _brush,
      target: _brush2,
      hueTolerance: _recolorHue,
      saturationTolerance: _recolorSat,
    );
    setState(() {
      _recolorSrc = _brush;
      _recolorDst = _brush2;
      _dominantsRefresh();
      _recomputeRecolorMask();
      _statusHint = changed == 0
          ? '没有与当前色同色系的像素（可换主色，或在「按色系替换」面板放宽容差）'
          : '已把与当前色同色系的 $changed 格换成第二色（整图）';
      _afterEdit(preview: false);
    });
    _refreshPreview(only: _layer);
  }

  // ===== 四期：渐变填充 =====

  /// 渐变落点：有选区就用选区（mask 限制）；没选区就取点击处所在 UV 面。
  int _applyGradientAt(int gx, int gy) {
    final sel = _selectionMask;
    UvRect? area;
    if (sel != null) {
      area = selectionBounds(sel);
    } else {
      final outer = _layer == SkinEditLayer.skin ? _focus?.outer : false;
      area = uvFaceAt(gx, gy, outer: outer)?.rect ??
          (outer == true ? null : _faceRectAt(gx, gy));
    }
    area ??= _viewBounds;
    final pal =
        _gradientPalette ? _skinPalette.map((e) => e.color).toList() : null;
    return fillGradient(
      _pixels,
      from: _brush,
      to: _brush2,
      area: area,
      radial: _gradientRadial,
      mask: sel,
      palette: pal,
    );
  }

  // ===== 颜色工具 =====

  void _swapBrushColors() {
    setState(() {
      final t = _brush;
      _brush = _brush2;
      _brush2 = t;
    });
  }

  void _selectBrushColor(Color c, {bool remember = true}) {
    setState(() {
      _brush = c;
      if (remember) _rememberColor(c);
      if (_tool == PaintTool.picker || _tool == PaintTool.eraser) {
        _tool = PaintTool.brush;
      }
    });
  }

  // ===== 视图 / 对比 / 缩放 =====

  void _toggleCompare() {
    final hasOrig =
        _layer == SkinEditLayer.cape ? _origCapePixels != null : _origSkinPixels != null;
    if (!hasOrig) return;
    setState(() {
      _showOriginal = !_showOriginal;
      _recomputeRecolorMask();
      _statusHint = _showOriginal ? '正在显示原图（对比模式，只读）' : '已回到当前绘制结果';
    });
  }

  /// 油漆桶「只填当前面」：找出点击处所在的内层 UV 面。
  UvRect? _faceRectAt(int gx, int gy) {
    for (final r in kBaseRegions) {
      final rect = UvRect(r.x, r.y, r.w, r.h);
      if (rect.contains(gx, gy)) return rect;
    }
    return null;
  }

  void _resetZoom() {
    setState(() {
      _zoom = 1.0;
      _pan = Offset.zero;
    });
  }

  String _hoverText() {
    final h = _hoverCell;
    if (h == null) return '悬停画布查看坐标与像素色（滚轮缩放 0.25–6.0× / 空格+拖动平移）';
    final c = readCell(_displayPixels, h.$1, h.$2);
    final hex = c == null || c.a == 0
        ? '透明'
        : '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    return '坐标 (${h.$1}, ${h.$2}) · $hex${_mirror ? ' · 镜像已开' : ''}';
  }

  // ===== 选区操作 =====

  void _clearSelection() {
    setState(() {
      _selectionMask = null;
      _selStart = null;
      _selEnd = null;
      _lassoPoints = [];
      _movingSelection = false;
    });
  }

  PaintRegion? _regionByName(String name) {
    for (final r in kBaseRegions) {
      if (r.name == name) return r;
    }
    return null;
  }

  String? _oppositeRegionName(String name) {
    const pairs = <String, String>{
      '右臂·前': '左臂·前',
      '左臂·前': '右臂·前',
      '右臂·后': '左臂·后',
      '左臂·后': '右臂·后',
      '右臂·右': '左臂·左',
      '左臂·左': '右臂·右',
      '右臂·左': '左臂·右',
      '左臂·右': '右臂·左',
      '右臂·顶': '左臂·顶',
      '左臂·顶': '右臂·顶',
      '右臂·下': '左臂·下',
      '左臂·下': '右臂·下',
      '右腿·前': '左腿·前',
      '左腿·前': '右腿·前',
      '右腿·后': '左腿·后',
      '左腿·后': '右腿·后',
      '右腿·右': '左腿·左',
      '左腿·左': '右腿·右',
      '右腿·左': '左腿·右',
      '左腿·右': '右腿·左',
      '右腿·顶': '左腿·顶',
      '左腿·顶': '右腿·顶',
      '右腿·下': '左腿·下',
      '左腿·下': '右腿·下',
    };
    return pairs[name];
  }

  void _selectionAction(void Function() body) {
    if (_selectionMask == null || _showOriginal) return;
    if (!_ensureEditable()) return;
    _pushUndo();
    setState(() {
      body();
      _afterEdit(preview: false);
    });
    _refreshPreview(only: _layer);
  }
}
