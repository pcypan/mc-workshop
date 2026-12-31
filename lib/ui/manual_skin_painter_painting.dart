// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _ManualSkinPainterPageState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterPainting on _ManualSkinPainterPageState {
  // ===== 写像素 =====

  /// 当前视图作为一个 [UvRect]，供镜像与填充限定范围用。
  ///
  /// **必须限定范围**：皮肤 UV 图里相邻部位常是同一片底色，不圈范围的话
  /// 「点在脸上」会把整个身体一起填掉。
  UvRect get _viewBounds => _focus == null
      ? const UvRect(0, 0, kCanvasSize, kCanvasSize)
      : UvRect(_focus!.x, _focus!.y, _focus!.w, _focus!.h);

  /// 笔刷落一格（含镜像）。
  ///
  /// 四期：足迹按 [_brushShape] 取形状偏移；画笔按 [_brushOpacity] source-over
  /// 混合（底色取起笔前快照 [_strokeBase]，同一笔重复经过只混一次）；
  /// [_dither] 开启时按有序阈值决定是否落笔（画笔与明暗笔都吃抖动）；
  /// 有选区时只写选区内的格（选区限制对画笔、抖动、明暗同样生效）。
  void _stampCell(int gx, int gy) {
    _noteActiveRegion(gx, gy);
    final cells = <(int, int)>[(gx, gy)];
    if (_mirror) {
      final mx = mirrorX(gx, _viewBounds);
      if (mx != null) cells.add((mx, gy));
    }
    final shape = (_tool == PaintTool.brush || _tool == PaintTool.eraser)
        ? _brushShape
        : BrushShape.square;
    final offsets = brushShapeOffsets(_brushSize, shape);
    final sel = _selectionMask;
    for (final (cx, cy) in cells) {
      for (final (dx, dy) in offsets) {
        final x = cx + dx, y = cy + dy;
        if (x < 0 || y < 0 || x >= kCanvasSize || y >= kCanvasSize) continue;
        if (sel != null && sel[y * kCanvasSize + x] == 0) continue;
        switch (_tool) {
          case PaintTool.eraser:
            writeCell(_pixels, x, y, null);
          case PaintTool.shade:
            if (_dither != DitherMode.none &&
                !ditherPasses(_dither, x, y, _ditherDensity)) {
              break;
            }
            shadeCell(
              _pixels,
              x,
              y,
              delta: _shadeDir == ShadeDirection.darken ? -0.08 : 0.08,
            );
          default:
            if (_dither != DitherMode.none &&
                _tool == PaintTool.brush &&
                !ditherPasses(_dither, x, y, _ditherDensity)) {
              break;
            }
            blendCell(
              _pixels,
              x,
              y,
              _brush,
              opacity: _brushOpacity,
              base: _strokeBase,
            );
        }
      }
    }
  }

  /// 落笔时记住身体部位，供部件侧栏重排推荐。只在部位变化时 setState，
  /// 避免拖动每一格都重建整页。
  void _noteActiveRegion(int gx, int gy) {
    if (_layer != SkinEditLayer.skin) return;
    final r = regionAt(gx, gy);
    if (r.isEmpty || r == _activeRegion) return;
    // 拖动中每过一格只更新字段，不触发整页重建；抬笔时 _strokeEnd 会统一刷新 UI。
    _activeRegion = r;
  }

  /// 把「拖拽成形」的起点到终点落成正式像素（含镜像）。
  void _commitShape(int x0, int y0, int x1, int y1) {
    _noteActiveRegion(x0, y0);
    // 主体 + （可选）镜像各画一份，保证左右对称。
    final pairs = <((int, int), (int, int))>[((x0, y0), (x1, y1))];
    if (_mirror) {
      final mb = _viewBounds;
      final mx0 = mirrorX(x0, mb);
      final mx1 = mirrorX(x1, mb);
      if (mx0 != null && mx1 != null) pairs.add(((mx0, y0), (mx1, y1)));
    }
    final color = _brush;
    for (final ((ax, ay), (bx, by)) in pairs) {
      switch (_tool) {
        case PaintTool.line:
          drawLine(_pixels, ax, ay, bx, by, color);
        case PaintTool.rect:
          drawRect(_pixels, ax, ay, bx, by, fill: false, color: color);
        case PaintTool.filledRect:
          drawRect(_pixels, ax, ay, bx, by, fill: true, color: color);
        default:
          break;
      }
    }
  }

  /// 记住用过的颜色，供调色板一键取。
  void _rememberColor(Color c) {
    _recentColors.removeWhere((e) => e.toARGB32() == c.toARGB32());
    _recentColors.insert(0, c);
    if (_recentColors.length > _ManualSkinPainterPageState._paletteLimit) {
      _recentColors.removeLast();
    }
  }

  void _pickColor(int gx, int gy, {bool keepTool = false}) {
    if (gx < 0 || gy < 0 || gx >= 64 || gy >= 64) return;
    final i = (gy * 64 + gx) * 4;
    // 吸管取「看到」的颜色：披风看披风缓冲，皮肤看可见层合成。
    final src = _displayPixels;
    if (src[i + 3] == 0) {
      widget.onWarn?.call('这个格是透明的，取不到颜色。');
      return;
    }
    setState(() {
      _brush = Color.fromARGB(
        255,
        src[i],
        src[i + 1],
        src[i + 2],
      );
      _rememberColor(_brush);
      // 吸管取完色自动回到画笔，符合"拿起来接着画"的直觉；Alt 临时取色保持原工具。
      if (!keepTool) _tool = PaintTool.brush;
    });
  }

  // ===== 部件池：贴入 =====

  /// 部件的默认落点：类别自带锚点（与挖件脚本 UV 一致）。
  (int, int) _partAnchor(SkinPartCategory cat) => (cat.anchorX, cat.anchorY);

  /// 把当前选中的部件按画笔色重着色后贴到画布。走 undo/预览链路，
  /// 和手动画的一笔完全一样可撤销。三种形态分派：
  /// 贴片/整面走单块 placePart（整面全不透明即整块覆盖）；联动壳走六面 placeKit。
  ///
  /// [dropCell] 为拖放落点（以落点为中心贴）；[anchorOverride] 供微调重贴。
  Future<void> _applyPart(
      {(int, int)? dropCell, (int, int)? anchorOverride, UvRect? faceRect}) async {
    if (_layer != SkinEditLayer.skin) return;
    if (!_ensureEditable()) return;
    // 3D 落点给了面矩形时，先确认部件整块塞得进这个面：塞不进就明确拒绝，
    // 而不是夹到一半越界到隔壁部位（那是"半个眼睛长在头顶"的来源）。
    final dropping = _selectedPart;
    if (faceRect != null && _partMode != _PartMode.shell && dropping != null) {
      if (!partFitsFace(dropping.w, dropping.h, faceRect)) {
        if (mounted) {
          setState(() => _statusHint =
              '「${dropping.category.label}」${dropping.w}×${dropping.h} 塞不进这个面'
              '（${faceRect.w}×${faceRect.h}）。换更小的部件，或用「整面替换」贴到更大的面。');
        }
        return;
      }
    }
    final brush = _brush.toARGB32();
    // 贴入前留一份像素底片：贴完后 diff 出真正被部件盖写的像素，
    // 记进 _pasteRecords 供「无+确认」按部位还原（只还原被盖的，不碰手绘）。
    final before = Uint8List.fromList(_pixels);
    _pushUndo();
    String hint;
    _LastPlacement? placement;
    if (_partMode == _PartMode.shell) {
      final kit = _selectedKit;
      if (kit == null) {
        hint = '先选一套联动壳';
      } else {
        final colored = recolorKit(kit, brush);
        placeKit(_pixels, kit, colored, mirror: _partMirror);
        hint = '已换「${kit.name}」整套六面并成套着色';
        placement = _LastPlacement(
          region: _activeRegion ?? 'arms',
          kit: kit,
          coloredKit: colored,
          anchorX: 0,
          anchorY: 0,
          dropPlaced: false,
          partMirror: _partMirror,
        );
      }
    } else {
      final part = _selectedPart;
      if (part == null) {
        hint = '先选一个部件';
      } else {
        final colored = recolorPart(part, brush);
        final (ax, ay) = anchorOverride ??
            (dropCell != null
                ? _dropAnchorFor(part, dropCell, faceRect)
                : _partAnchor(part.category));
        final mirrorTo = part.category.mirrorAnchor;
        if (_partMirror && mirrorTo != null) {
          // 四肢镜像：左右臂/腿是 y16 / y48 两个独立 UV 区，原锚点 + 对侧锚点各贴一份，
          // 对侧那份像素左右翻转。和画笔"两边都落笔"一致，画面另一半才会跟着有部件。
          placePart(_pixels, colored,
              w: part.w, h: part.h, anchorX: ax, anchorY: ay);
          placePart(_pixels, colored,
              w: part.w,
              h: part.h,
              anchorX: mirrorTo.$1,
              anchorY: mirrorTo.$2,
              mirror: true);
        } else {
          // 非四肢（脸/身/帽）仍按块内翻转；单侧部件未开镜像时保持原样贴一份。
          placePart(
            _pixels,
            colored,
            w: part.w,
            h: part.h,
            anchorX: ax,
            anchorY: ay,
            mirror: _partMirror && mirrorTo == null,
          );
        }
        hint = '已${part.category.isPanel ? '替换整面' : '贴入'}「${part.category.label}」并换成当前画笔色';
        placement = _LastPlacement(
          region: _activeRegion ?? 'arms',
          part: part,
          coloredPart: colored,
          anchorX: ax,
          anchorY: ay,
          dropPlaced: dropCell != null || anchorOverride != null,
          partMirror: _partMirror,
        );
      }
    }
    // 记下这次贴入实际改写的像素（透明区不覆盖，diff 自动跳过），
    // 落到「当前落笔部位」名下；没落过笔就归到 'arms' 兜底，
    // 保证「无+确认」总能清掉最近贴的那批部件。
    _recordPaste(before);
    _lastPlacement = placement;
    if (_selectedPart != null) _rememberRecentPart(_selectedPart!.id);
    if (_selectedKit != null) _rememberRecentPart(_selectedKit!.id);
    _rememberColor(_brush);
    _ghostCell = null;
    _ghostData = null;
    _afterEdit(preview: false);
    await _refreshPreview(only: _layer);
    if (mounted) setState(() => _statusHint = hint);
  }

  /// 微调最近一次贴入的部件 1 格：先还原上次贴入覆盖区，再在新位置重贴。
  Future<void> _nudgeLastPlacement(int dx, int dy) async {
    final last = _lastPlacement;
    if (last == null || last.part == null || last.coloredPart == null) return;
    if (_layer != SkinEditLayer.skin) return;
    if (!_ensureEditable()) return;
    final part = last.part!;
    final nx = last.anchorX + dx;
    final ny = last.anchorY + dy;
    if (nx < 0 || ny < 0 || nx + part.w > 64 || ny + part.h > 64) return;
    // 还原最近一次贴入（仅当记录仍存在）。
    if (_pasteRecords.isNotEmpty) {
      _pushUndo();
      final rec = _pasteRecords.removeLast();
      setState(() {
        restorePaste(_pixels, rec);
      });
    }
    final colored = last.coloredPart!;
    final mirrorTo = part.category.mirrorAnchor;
    setState(() {
      if (last.partMirror && mirrorTo != null) {
        placePart(_pixels, colored,
            w: part.w, h: part.h, anchorX: nx, anchorY: ny);
        placePart(_pixels, colored,
            w: part.w,
            h: part.h,
            anchorX: mirrorTo.$1,
            anchorY: mirrorTo.$2,
            mirror: true);
      } else {
        placePart(_pixels, colored,
            w: part.w,
            h: part.h,
            anchorX: nx,
            anchorY: ny,
            mirror: last.partMirror && mirrorTo == null);
      }
      _lastPlacement = _LastPlacement(
        region: last.region,
        part: part,
        coloredPart: colored,
        anchorX: nx,
        anchorY: ny,
        dropPlaced: true,
        partMirror: last.partMirror,
      );
    });
    _afterEdit(preview: false);
    await _refreshPreview(only: _layer);
    if (mounted) setState(() => _statusHint = '已微调到 ($nx, $ny)');
  }

  /// 把这次贴入实际改写的像素记成一条记录，落到当前落笔部位名下。
  /// 没落过笔就归到 'arms' 兜底，保证「无+确认」总能清掉最近贴的那批部件。
  void _recordPaste(Uint8List before) {
    final rec = capturePaste(before, _pixels, _activeRegion ?? 'arms');
    if (rec.offsets.isEmpty) return;
    _pasteRecords.add(rec);
    if (_pasteRecords.length > _ManualSkinPainterPageState._pasteRecordLimit) {
      _pasteRecords.removeAt(0);
    }
  }

  /// 「无 + 确认」：把当前落笔部位上部件贴入时盖写的像素还原成贴入前的值。
  /// 只动落在 [region] 的那批记录，逆序还原（后贴的先撤），不碰其它部位和手绘。
  Future<void> _clearRegionParts() async {
    if (_layer != SkinEditLayer.skin) return;
    if (!_ensureEditable()) return;
    final region = _activeRegion ?? 'arms';
    // 找出属于该部位的记录；没有就只清状态，不动画布。
    final hits = _pasteRecords.where((r) => r.region == region).toList();
    if (hits.isEmpty) {
      if (mounted) {
        setState(() {
          _clearRegionPending = false;
          _statusHint = '当前部位没有可清除的部件贴图';
        });
      }
      return;
    }
    _pushUndo();
    setState(() {
      for (final rec in hits.reversed) {
        restorePaste(_pixels, rec);
      }
      _pasteRecords.removeWhere((r) => r.region == region);
      _lastPlacement = null;
      _afterEdit(preview: false);
    });
    await _refreshPreview(only: _layer);
    if (mounted) {
      setState(() {
        _clearRegionPending = false;
        _statusHint = '已清除「${_regionCn(region)}」的部件贴图，可以直接手绘';
      });
    }
  }
}
