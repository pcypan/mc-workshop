// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _ManualSkinPainterPageState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainter3dTrace on _ManualSkinPainterPageState {
  // ===== 部件拖放 =====
  /// 把拖入的部件/壳贴到拖放格（拖放点为部件中心）。
  Future<void> _placeDropped(_PartDragData data, (int, int) cell,
      {UvRect? faceRect}) async {
    if (_layer != SkinEditLayer.skin) {
      widget.onWarn?.call('只能在皮肤层贴部件，请先切到皮肤层。');
      return;
    }
    if (data.kit != null) {
      setState(() {
        _partMode = _PartMode.shell;
        _shellName = data.shellName ?? _shellName;
        _selectedKit = data.kit;
        _selectedPart = null;
        _clearRegionPending = false;
      });
      await _applyPart(dropCell: cell, faceRect: faceRect);
    } else if (data.part != null) {
      setState(() {
        _partMode = data.part!.category.isPanel ? _PartMode.panel : _PartMode.patch;
        _partCategory = data.part!.category;
        _selectedPart = data.part;
        _selectedKit = null;
        _clearRegionPending = false;
      });
      await _applyPart(dropCell: cell, faceRect: faceRect);
    }
    _rememberRecentPart(data.key);
  }

  void _rememberRecentPart(String key) {
    _recentPartIds.remove(key);
    _recentPartIds.insert(0, key);
    if (_recentPartIds.length > 8) _recentPartIds.removeLast();
  }

  /// 拖入画布时计算落点锚点（居中到拖放格）。
  ///
  /// 给了 [faceRect] 时改成「在面内居中 + 夹回面矩形」：3D 落点常常贴着
  /// 面的边缘，纯居中会整块飘到隔壁部位去。
  (int, int) _dropAnchorFor(SkinPart part, (int, int) cell, [UvRect? faceRect]) {
    if (faceRect != null) {
      final inside =
          anchorCenteredInFace(cell.$1, cell.$2, part.w, part.h, faceRect);
      if (inside != null) return inside;
    }
    final ax = (cell.$1 - part.w ~/ 2).clamp(0, 64 - 1);
    final ay = (cell.$2 - part.h ~/ 2).clamp(0, 64 - 1);
    return (ax, ay);
  }

  // ===== 3D 落点：拾取 → 部位校验 → 仍走 _placeDropped =====

  /// 部件分类属于哪个部位 / 哪一层：看它默认锚点落在哪个 UV 面就知道了，
  /// 不另写一张 category → part 的表（写了必然和部件池脱节）。
  UvFace? _categoryFace(SkinPartCategory cat) =>
      uvFaceAt(cat.anchorX, cat.anchorY);

  UvFace? _faceOf(String part, String face, {required bool outer}) {
    for (final f in kAllSkinFaces) {
      if (f.part == part && f.face == face && f.outer == outer) return f;
    }
    return null;
  }

  /// 拖动经过 3D 视图：拾取当前格并让页面画幽灵格。
  ///
  /// 节流在视图内部做（同一时刻只允许一个拾取在途），这里不用再管——
  /// 每一帧都发一个 await 才是拖动迟滞的真凶。
  Future<void> _hover3dDuringDrag(Offset globalPos) async {
    final st = _view3dKey.currentState;
    final box = _view3dBoxKey.currentContext?.findRenderObject();
    if (st == null || box is! RenderBox) return;
    final hit = await st.hoverAt(box.globalToLocal(globalPos));
    if (!mounted) return;
    if (hit?.gx != _drag3dHit?.gx ||
        hit?.gy != _drag3dHit?.gy ||
        hit?.part != _drag3dHit?.part) {
      setState(() => _drag3dHit = hit);
    }
  }

  /// 松手：把落点翻成网格坐标，做部位校验，再交给原地贴入链路。
  Future<void> _dropOn3d(DragTargetDetails<_PartDragData> details) async {
    final st = _view3dKey.currentState;
    final box = _view3dBoxKey.currentContext?.findRenderObject();
    setState(() => _drag3dHit = null);
    if (st == null || box is! RenderBox) return;
    final hit = await st.pickAt(box.globalToLocal(details.offset), force: true);
    await st.clearHover();
    if (!mounted) return;
    if (hit == null) {
      setState(() => _pick3dNote = '落点不在模型上，松手要落在人物身上');
      widget.onWarn?.call('落点不在模型上，请松手在人物身上。');
      return;
    }
    final hitFace = uvFaceAt(hit.gx, hit.gy, outer: hit.outer);
    final data = details.data;
    final cat = data.part?.category;
    UvRect? faceRect;
    if (hitFace != null && cat != null) {
      final catFace = _categoryFace(cat);
      if (catFace != null &&
          (catFace.part != hitFace.part || catFace.outer != hitFace.outer)) {
        final msg = '「${cat.label}」属于 ${partLabel(catFace.part)}，'
            '落点是 ${hitFace.label}——请贴到对应部位。';
        setState(() => _pick3dNote = msg);
        widget.onWarn?.call(msg);
        return;
      }
      // 同部位同层：锚点夹在「同类面」里，落点只在这个面上挪，不跨到隔壁面。
      final sameFace =
          _faceOf(hitFace.part, catFace?.face ?? hitFace.face, outer: hitFace.outer);
      faceRect = (sameFace ?? hitFace).rect;
    }
    setState(() => _pick3dNote =
        '已贴到 ${hitFace?.label ?? '(${hit.gx},${hit.gy})'}');
    await _placeDropped(data, (hit.gx, hit.gy), faceRect: faceRect);
  }

  // ===== 三期：3D 直接涂画 =====

  /// 开关 3D 涂画。只作用于皮肤层和可用的 3D 视图；走不通就明确提示、不改状态。
  Future<void> _set3dPaint(bool on) async {
    final st = _view3dKey.currentState;
    if (on) {
      if (_layer != SkinEditLayer.skin) {
        setState(() => _pick3dNote = '3D 涂画只作用于皮肤层：披风请在 2D 画布上绘制');
        return;
      }
      if (st == null || (!st.available && !widget.debugAllow3dPaint)) {
        setState(() => _pick3dNote =
            '3D 涂画不可用：3D 视图尚未就绪或 WebView2 运行时缺失，2D 画布与部件拖放不受影响');
        return;
      }
    }
    setState(() {
      _paint3d = on;
      _paint3dHit = null;
      _pick3dNote = on
          ? '3D 涂画已开启：左键在模型上落笔，右键拖动旋转，滚轮缩放'
          : '已退出 3D 涂画：左键拖动恢复旋转视角';
      _statusHint = on ? '3D 涂画中：左键落笔 / 右键旋转' : '已退出 3D 涂画';
    });
    await st?.setPaintMode(on, brushSize: _brushSize);
  }

  /// 页面推来的 3D 涂画事件（left down/move/up → postMessage）。
  /// 直接喂给与 2D 画布同一套笔触函数，像素结果逐格一致。
  void _on3dPaint(SkinPaintEvent e) {
    if (!mounted || !_paint3d) return;
    if (_layer != SkinEditLayer.skin) return;
    switch (e.phase) {
      case SkinPaintPhase.down:
        final hit = e.hit;
        if (hit == null) return;
        _paint3dHit = hit;
        if (_showOriginal) {
          widget.onWarn?.call('当前显示原图（对比模式），关闭对比后再涂画。');
          return;
        }
        _strokeBegin((hit.gx, hit.gy));
        _schedulePaint3dPreview();
      case SkinPaintPhase.move:
        final hit = e.hit;
        if (hit == null) return;
        _paint3dHit = hit;
        _strokeContinue((hit.gx, hit.gy));
        _schedulePaint3dPreview();
      case SkinPaintPhase.up:
        _paint3dPreviewTimer?.cancel();
        _paint3dPreviewTimer = null;
        _strokeEnd();
        if (mounted) {
          final hit = _paint3dHit;
          final label = hit == null
              ? ''
              : '${uvFaceAt(hit.gx, hit.gy, outer: hit.outer)?.label ?? ''} ';
          setState(() {
            _pick3dNote = '3D 涂画：一笔已写入（$label可 Ctrl+Z 撤销）';
            // 清掉落点，让面板底部显示上面这条「一笔已写入」提示
            _paint3dHit = null;
          });
        }
    }
  }
  /// 3D 涂画过程中的实时回显：节流刷新当前图层纹理（80ms 一次），
  /// 抬笔后仍由 _strokeEnd → _afterEdit 的防抖预览做最终落盘。
  void _schedulePaint3dPreview() {
    if (_paint3dPreviewTimer != null) return;
    _paint3dPreviewTimer = Timer(const Duration(milliseconds: 80), () {
      _paint3dPreviewTimer = null;
      if (!mounted || !_paint3d) return;
      _refreshPreview(only: _layer);
    });
  }

  // ===== 参考图描摹 =====

  Future<void> _pickTraceImage() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
        dialogTitle: '选一张参考图垫在画布下面',
      );
      final file = picked?.files.isNotEmpty == true ? picked!.files.first : null;
      if (file == null) return;
      var bytes = file.bytes;
      if (bytes == null && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes == null) return;
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (!mounted) return;
      setState(() {
        _traceImage?.dispose();
        _traceImage = img;
        _traceRgba = data?.buffer.asUint8List();
        _traceImgW = img.width;
        _traceImgH = img.height;
        _traceScale = 1;
        _traceOffset = Offset.zero;
        _traceVisible = true;
        _traceSwatches = const [];
      });
    } catch (e) {
      widget.onWarn?.call('读取参考图失败：$e');
    }
  }

  void _clearTrace() {
    setState(() {
      _traceImage?.dispose();
      _traceImage = null;
      _traceRgba = null;
      _traceImgW = 0;
      _traceImgH = 0;
      _traceSwatches = const [];
      _traceScale = 1;
      _traceOffset = Offset.zero;
    });
  }

  /// 底图落位：整块画布就是「当前面」（聚焦时画布本身就是那个面），
  /// 所以按面贴入 = 铺满当前画布 + 超出部分裁掉。
  ({Rect dest, Rect clip})? _traceGeometry(double w, double h) {
    final img = _traceImage;
    if (img == null || !_traceVisible || w <= 0 || h <= 0) return null;
    final view = Rect.fromLTWH(0, 0, w, h);
    final dest = traceDestRect(
      target: view,
      image: Size(img.width.toDouble(), img.height.toDouble()),
      scale: _traceScale,
      offset: _traceOffset,
    );
    return (dest: dest, clip: view);
  }

  /// 取色：只看「当前铺在面上的那一块」，整图平均出来永远是灰的。
  List<ui.Color> _traceColorsForCurrentFace() {
    final rgba = _traceRgba;
    final img = _traceImage;
    if (rgba == null || img == null) return const [];
    final faceW = (_focus?.w ?? 64).toDouble();
    final faceH = (_focus?.h ?? _layer.bufferRows).toDouble();
    final imgSize = Size(img.width.toDouble(), img.height.toDouble());
    final view = Rect.fromLTWH(0, 0, faceW, faceH);
    final dest = traceDestRect(
        target: view, image: imgSize, scale: _traceScale, offset: _traceOffset);
    final src = traceSourceRegion(dest: dest, image: imgSize, visible: view);
    return dominantColorsFromRgba(
      rgba: rgba,
      width: img.width,
      height: img.height,
      region: src,
    );
  }

  // ===== 键盘快捷键 =====

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent && !_spaceDown) {
        setState(() => _spaceDown = true);
      } else if (event is KeyUpEvent && _spaceDown) {
        setState(() {
          _spaceDown = false;
          _panning = false;
        });
      }
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final ctrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (ctrl || HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    // 描摹底图微调：底图不写像素，方向键只挪它，所以优先级高于工具键。
    if (_traceImage != null) {
      const step = 2.0;
      Offset? delta;
      if (key == LogicalKeyboardKey.arrowLeft) delta = const Offset(-step, 0);
      if (key == LogicalKeyboardKey.arrowRight) delta = const Offset(step, 0);
      if (key == LogicalKeyboardKey.arrowUp) delta = const Offset(0, -step);
      if (key == LogicalKeyboardKey.arrowDown) delta = const Offset(0, step);
      if (delta != null) {
        setState(() => _traceOffset = _traceOffset + delta!);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.keyB) {
      _selectTool(PaintTool.brush);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyE) {
      _selectTool(PaintTool.eraser);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyG) {
      _selectTool(PaintTool.fill);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyL) {
      _selectTool(PaintTool.line);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyR) {
      _selectTool(PaintTool.rect);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF) {
      _selectTool(PaintTool.filledRect);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP) {
      _selectTool(PaintTool.picker);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyS) {
      _selectTool(PaintTool.shade);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyX) {
      _swapBrushColors();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _clearSelection();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) {
      if (_selectionMask != null) {
        _selectionAction(() => clearSelectionPixels(_pixels, _selectionMask!));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final ch = event.character;
    if (ch == '1' || ch == '2' || ch == '3' || ch == '4') {
      final s = int.parse(ch!);
      setState(() => _brushSize = s);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _selectTool(PaintTool t) {
    setState(() {
      _tool = t;
      _shapeStart = null;
      _shapeEnd = null;
      _dragKey = null;
      _selStart = null;
      _selEnd = null;
      _lassoPoints = [];
      _strokeFace = null;
      _strokeBase = null;
    });
  }
}
