part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterCanvas on _ManualSkinPainterPageState {
  Widget _buildCanvas(McColors c, double side) {
    // 聚焦某个部位时把该区域放大到整块画布尺寸，便于逐格画。
    final region = _focus;
    final viewW = region?.w ?? 64;
    final viewH = region?.h ?? _layer.bufferRows;

    // 视图边长按区域长宽比计算，保证格子是正方形。
    final cell = side / (viewW > viewH ? viewW : viewH);
    final canvasW = cell * viewW;
    final canvasH = cell * viewH;
    // 画布显示合成结果：隐藏的层不参与，改透明度/切层立刻可见。
    final shownPixels = _displayPixels;

  Offset clampPan(Offset p, double z) {
    // 缩小态（z<=1）内容小于画布、居中显示，没有可平移余量；
    // 且 z<1 时 maxD 为负，clamp(min>max) 会抛 RangeError，直接归零。
    if (z <= 1.0) return Offset.zero;
    final maxDx = (canvasW * z - canvasW) / 2;
    final maxDy = (canvasH * z - canvasH) / 2;
      return Offset(
        p.dx.clamp(-maxDx, maxDx).toDouble(),
        p.dy.clamp(-maxDy, maxDy).toDouble(),
      );
    }

    final canvas = Container(
      key: _canvasKey,
      decoration: BoxDecoration(
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(4),
      ),
      width: canvasW,
      height: canvasH,
      clipBehavior: Clip.hardEdge,
      child: Listener(
        onPointerSignal: (e) {
          if (e is! PointerScrollEvent) return;
          // 独占滚轮：注册到 pointerSignalResolver（同一事件全局只有一个
          // 回调生效，见 wheel_scroll.dart 同款机制）。画布比外层页面更深、
          // 先注册者赢——鼠标停在画布上滚动时页面不再跟着滚走，画布位置
          // 保持不动。缩放到边界也照常吃掉事件，不让页面「接盘」。
          GestureBinding.instance.pointerSignalResolver.register(e, (event) {
            final scroll = event as PointerScrollEvent;
            final oldZoom = _zoom;
            final factor = scroll.scrollDelta.dy > 0 ? 0.88 : 1.14;
            final next =
                (oldZoom * factor).clamp(_ManualSkinPainterPageState._minZoom, _ManualSkinPainterPageState._maxZoom).toDouble();
            if (next == oldZoom) return;
            _zoom = next;
            _pan = next <= 1.001 ? Offset.zero : clampPan(_pan, next);
            _notifyCanvas();
          });
        },
        child: MouseRegion(
          onHover: (e) {
            final p = _toGrid(e.localPosition, cell, region, viewW);
            if (p != _hoverCell) {
              _hoverCell = p;
              _notifyCanvas();
            }
          },
          onExit: (_) {
            if (_hoverCell != null) {
              _hoverCell = null;
              _notifyCanvas();
            }
          },
          child: GestureDetector(
            key: const Key('manual_canvas'),
            // 所有手势统一走 _toGrid：把画布局部坐标换成全图 64×64 坐标。
            onPanStart: (d) {
              if (_spaceDown) {
                _panning = true;
                _panStartLocal = d.localPosition;
                _panStartOffset = _pan;
                _notifyCanvas();
                return;
              }
              final p = _toGrid(d.localPosition, cell, region, viewW);
              if (p != null) _strokeBegin(p);
            },
            onPanUpdate: (d) {
              if (_panning) {
                final delta = d.localPosition - _panStartLocal;
                _pan = clampPan(_panStartOffset + delta, _zoom);
                _notifyCanvas();
                return;
              }
              final p = _toGrid(d.localPosition, cell, region, viewW);
              if (p != null) _strokeContinue(p);
            },
            onPanEnd: (_) {
              if (_panning) {
                _panning = false;
                _notifyCanvas();
                return;
              }
              _strokeEnd();
            },
            onPanCancel: () {
              if (_panning) {
                _panning = false;
                _notifyCanvas();
                return;
              }
              _strokeEnd();
            },
            onLongPressStart: (d) {
              // 长按取色：手绘时最常用的动作——「把这块的颜色拿来接着画」。
              if (_showOriginal) return;
              final p = _toGrid(d.localPosition, cell, region, viewW);
              if (p == null) return;
              HapticFeedback.mediumImpact();
              _pickColor(p.$1, p.$2);
            },
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _SkinCanvasPainter(
                pixels: shownPixels,
                region: region,
                bufferHeight: _layer.bufferRows,
                gridLine: c.line.withValues(alpha: 0.35),
                focusRing: c.diamond,
                zoom: _zoom,
                pan: _pan,
                // 形状工具的实时预览：只画在预览层，抬手才写进像素。
                shapeStart: _shapeStart,
                shapeEnd: _shapeEnd,
                shapeTool: _tool,
                shapeColor: _brush,
                mirrorAxisX: _mirror
                    ? (region?.x ?? 0) + ((region?.w ?? 64) / 2)
                    : null,
                selectionMask: _showOriginal ? null : _selectionMask,
                previewMask: _showOriginal
                    ? null
                    : (_recolorMask ?? (_tool.isSelection ? null : null)),
                previewColor: _recolorDst,
                selStart: _selStart,
                selEnd: _selEnd,
                lassoPoints: _lassoPoints,
                hoverCell: _hoverCell,
                layerView: _layerView,
                showSeams: _showSeams,
                showOuterOnlySkin: _layer == SkinEditLayer.skin,
                ghostCell: _ghostCell,
                ghostData: _ghostData,
                ghostColor: _brush,
                traceImage: _traceImage,
                traceOpacity: _traceOpacity,
                traceFlip: _traceFlip,
                traceDest: _traceGeometry(canvasW, canvasH)?.dest,
                traceClip: _traceGeometry(canvasW, canvasH)?.clip,
              ),
            ),
            ),
          ),
        ),
      ),
    );

    // 重置缩放按钮浮在画布右上角（用户要求从下方信息行移过来）：
    // 缩放态常驻可见，随改随点，不用眼睛离开画布去找。
    final canvasWithZoomReset = Stack(
      alignment: Alignment.center,
      children: [
        canvas,
        if (_zoom != 1.0)
          Positioned(
            top: 6,
            right: 6,
            child: Tooltip(
              message: '恢复 1:1 视图（滚轮缩放 0.25–6.0×）',
              child: InkWell(
                key: const Key('manual_zoom_reset'),
                onTap: _resetZoom,
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: c.card.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: c.line2.withValues(alpha: 0.7)),
                  ),
                  child: Text(
                    '重置缩放 ${_zoom.toStringAsFixed(1)}×',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    // 拖放部件到画布：长按货架部件拖进来，松手即按落点贴入。
    return DragTarget<_PartDragData>(
      onWillAcceptWithDetails: (d) => _layer == SkinEditLayer.skin,
      onMove: (d) {
        final box = _canvasKey.currentContext?.findRenderObject();
        if (box is! RenderBox) return;
        final p = _toGrid(
            box.globalToLocal(d.offset), cell, region, viewW);
        if (p != null) {
          _ghostCell = p;
          _ghostData = d.data;
          _notifyCanvas();
        }
      },
      onLeave: (_) {
        if (_ghostCell != null) {
          _ghostCell = null;
          _ghostData = null;
          _notifyCanvas();
        }
      },
      onAcceptWithDetails: (d) {
        final box = _canvasKey.currentContext?.findRenderObject();
        _ghostCell = null;
        _ghostData = null;
        _notifyCanvas();
        if (box is! RenderBox) return;
        final p = _toGrid(box.globalToLocal(d.offset), cell, region, viewW);
        if (p != null) _placeDropped(d.data, p);
      },
      builder: (ctx, candidates, rejected) {
        return MouseRegion(
          cursor: _spaceDown
              ? SystemMouseCursors.grab
              : (candidates.isNotEmpty
                  ? SystemMouseCursors.alias
                  : MouseCursor.defer),
          child: canvasWithZoomReset,
        );
      },
    );
  }

  /// 当前聚焦区恰好是**一个** UV 面时返回该面（外层聚焦是 3 面合并的宽矩形，
  /// 返回 null，由起笔落点决定源面）。
  UvFace? _faceForFocus() {
    final f = _focus;
    if (f == null) return null;
    return uvFaceByRect(UvRect(f.x, f.y, f.w, f.h), outer: f.outer);
  }

  /// 画布局部坐标 → 全图网格坐标。聚焦态加上区域偏移，缩放/平移按当前视图换算。
  ///
  /// 跨面续笔：聚焦单面（或起笔后）且工具是连续笔时，指针越出源面矩形不乱落
  /// 到图集里的邻居，而是按立方体几何折叠到相邻面（见 skin_uv_wrap.dart）。
  (int, int)? _toGrid(
    Offset local,
    double cell,
    PaintRegion? region,
    int viewW,
  ) {
    final ox = region?.x ?? 0;
    final oy = region?.y ?? 0;
    final vw = region?.w ?? 64;
    final vh = region?.h ?? _layer.bufferRows;
    final z = cell * _zoom;
    final originX = -(vw * cell * (_zoom - 1)) / 2 + _pan.dx;
    final originY = -(vh * cell * (_zoom - 1)) / 2 + _pan.dy;
    var gx = ((local.dx - originX) / z).floor() + ox;
    var gy = ((local.dy - originY) / z).floor() + oy;
    if (_crossFace && region != null && _tool.isContinuous) {
      final src = _strokeFace ?? _faceForFocus();
      if (src != null && !src.rect.contains(gx, gy)) {
        final wrapped = wrapAcrossFaces(src, gx, gy);
        if (wrapped != null) {
          gx = wrapped.gx;
          gy = wrapped.gy;
        }
      }
    }
    if (gx < 0 || gy < 0 || gx >= 64 || gy >= _layer.bufferRows) return null;
    return (gx, gy);
  }

  /// 起笔。
  ///
  /// 分多条路：连续笔立刻落格；形状工具只记起点预览；选区工具建立/移动选区。
  void _strokeBegin((int, int) p) {
    HapticFeedback.selectionClick();
    _strokeFace = null;
    _strokeBase = null;

    if (_showOriginal) {
      widget.onWarn?.call('当前显示原图（对比模式），关闭对比后再编辑。');
      return;
    }

    // Alt+左键：临时吸管取色，不改变当前工具。
    if (HardwareKeyboard.instance.isAltPressed) {
      _pickColor(p.$1, p.$2, keepTool: true);
      return;
    }

    // 五期：锁定 / 隐藏的图层不接收任何写入（取色、选区仍可用）。
    if (_tool != PaintTool.picker &&
        _tool != PaintTool.select &&
        _tool != PaintTool.lasso &&
        !_ensureEditable()) {
      return;
    }

    // 渐变填充：一次点击即落一次（选区优先，否则点击处所在 UV 面）。
    if (_tool == PaintTool.gradient) {
      _refreshUi(() {
        _pushUndo();
        final n = _applyGradientAt(p.$1, p.$2);
        _statusHint = n == 0 ? '渐变没有落到任何格子' : '已渐变填充 $n 格';
        _afterEdit(preview: false);
      });
      _refreshPreview(only: _layer);
      return;
    }

    // 跨面续笔：连续笔起笔时记下「源面」——聚焦区是单面就是它；外层宽矩形
    // 聚焦时按落点所在的面。
    if (_crossFace && _tool.isContinuous && _focus != null) {
      _strokeFace = _faceForFocus() ??
          uvFaceAt(p.$1, p.$2, outer: _focus!.outer);
    }

    // 选区工具：选框拖拽新建/移动；套索拖拽手绘多边形。
    if (_tool == PaintTool.select) {
      final mask = _selectionMask;
      if (mask != null && mask[p.$2 * 64 + p.$1] != 0) {
        // 点在选区内：拖动移动选区内容。
        _pushUndo();
        _refreshUi(() {
          _movingSelection = true;
          _moveStart = p;
          _moveBeforePixels = Uint8List.fromList(_pixels);
          _moveBeforeMask = Uint8List.fromList(mask);
          _selStart = null;
          _selEnd = null;
        });
        return;
      }
      _refreshUi(() {
        _selectionMask = null;
        _movingSelection = false;
        _selStart = p;
        _selEnd = p;
        _lassoPoints = [];
      });
      return;
    }
    if (_tool == PaintTool.lasso) {
      _refreshUi(() {
        _selectionMask = null;
        _selStart = p;
        _selEnd = p;
        _lassoPoints = [p];
      });
      return;
    }

    // 吸管不写像素，也就没有"撤销"可言——单独处理，不压栈。
    if (_tool == PaintTool.picker) {
      _pickColor(p.$1, p.$2);
      return;
    }

    _refreshUi(() {
      if (_tool.isShape) {
        _shapeStart = p;
        _shapeEnd = p;
        return;
      }
      _pushUndo();
      if (_tool == PaintTool.fill) {
        final bounds = _fillLimitFace
            ? (_faceRectAt(p.$1, p.$2) ?? _viewBounds)
            : _viewBounds;
        floodFill(_pixels, p.$1, p.$2, _brush,
            bounds: bounds, tolerance: _fillTolerance.round());
      } else {
        // 半透明画笔：起笔前先留一份快照，同一笔里重复经过同一格时以快照为底
        // 只混一次，不会越描越实。
        if (_tool == PaintTool.brush && _brushOpacity < 0.999) {
          _strokeBase = Uint8List.fromList(_pixels);
        }
        _stampCell(p.$1, p.$2);
      }
      _dragKey = p.$2 * 64 + p.$1;
    });
  }

  /// 拖动。
  void _strokeContinue((int, int) p) {
    if (_showOriginal) return;
    // 起笔时被锁/隐藏拦下（或中途被锁）：拖动也不能隔空写像素（静默，不刷提示）。
    if (!_activeLayerWritable &&
        _tool != PaintTool.select &&
        _tool != PaintTool.lasso) {
      return;
    }
    if (_tool == PaintTool.select) {
      if (_movingSelection) {
        final before = _moveBeforePixels;
        final beforeMask = _moveBeforeMask;
        final start = _moveStart;
        if (before == null || beforeMask == null || start == null) return;
        final dx = p.$1 - start.$1;
        final dy = p.$2 - start.$2;
        _pixels.setAll(0, before);
        _selectionMask = moveSelection(_pixels, beforeMask, dx, dy);
        _notifyCanvas();
        return;
      }
      if (_selStart != null) {
        if (_selEnd == p) return;
        _selEnd = p;
        _notifyCanvas();
      }
      return;
    }
    if (_tool == PaintTool.lasso) {
      if (_lassoPoints.isNotEmpty && _lassoPoints.last == p) return;
      _lassoPoints.add(p);
      _selEnd = p;
      _notifyCanvas();
      return;
    }
    if (_tool.isShape) {
      if (_shapeEnd == p) return;
      _shapeEnd = p;
      _notifyCanvas();
      return;
    }
    if (_tool == PaintTool.picker || _tool == PaintTool.fill) {
      // 取色/填充是一次性动作，拖着不该连续触发。
      return;
    }
    if (_tool == PaintTool.gradient) return;
    final key = p.$2 * 64 + p.$1;
    if (key == _dragKey) return;
    _stampCell(p.$1, p.$2);
    _dragKey = key;
    _notifyCanvas();
  }

  /// 抬手：形状/选区到这里才真正完成。
  void _strokeEnd() {
    if (_showOriginal) return;
    if (_tool == PaintTool.select) {
      if (_movingSelection) {
        _refreshUi(() {
          _movingSelection = false;
          _moveBeforePixels = null;
          _moveBeforeMask = null;
          _moveStart = null;
        });
        _afterEdit();
        return;
      }
      final a = _selStart;
      final b = _selEnd;
      if (a != null && b != null) {
        final left = a.$1 < b.$1 ? a.$1 : b.$1;
        final top = a.$2 < b.$2 ? a.$2 : b.$2;
        final w = (a.$1 - b.$1).abs() + 1;
        final h = (a.$2 - b.$2).abs() + 1;
        _refreshUi(() {
          _selectionMask = selectionMaskFromRect(UvRect(left, top, w, h));
          _selStart = null;
          _selEnd = null;
        });
      }
      return;
    }
    if (_tool == PaintTool.lasso) {
      final pts = List<(int, int)>.of(_lassoPoints);
      _refreshUi(() {
        if (pts.length >= 3) {
          _selectionMask = selectionMaskFromPolygon(pts);
        }
        _selStart = null;
        _selEnd = null;
        _lassoPoints = [];
      });
      return;
    }
    final start = _shapeStart;
    final end = _shapeEnd;
    var edited = false;
    if (_tool.isShape && start != null && end != null) {
      _refreshUi(() {
        _pushUndo();
        _commitShape(start.$1, start.$2, end.$1, end.$2);
        _shapeStart = null;
        _shapeEnd = null;
      });
      edited = true;
    } else if (_dragKey != null) {
      edited = true;
    }
    _dragKey = null;
    _strokeBase = null;
    _strokeFace = null;
    if (edited) {
      // 抬笔后：更新主色/换色掩码、安排防抖预览与草稿保存。
      _refreshUi(() => _afterEdit());
    }
  }

  Widget _miniColor({
    required McColors c,
    required Key key,
    required Color color,
    required String label,
    required Future<void> Function() onPick,
  }) {
    return InkWell(
      key: key,
      onTap: onPick,
      borderRadius: BorderRadius.circular(6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: c.line),
            ),
          ),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 11.5, color: c.muted)),
        ],
      ),
    );
  }

  Widget _buildRecolorPanel(McColors c) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.palette_outlined, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Text('按色系替换（保留明暗层次）',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.text)),
              const Spacer(),
              TextButton(
                onPressed: () => _refreshUi(() {
                  _recolorPanelOpen = false;
                  _recomputeRecolorMask();
                }),
                child: const Text('收起', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _miniColor(
                c: c,
                key: const Key('manual_recolor_src'),
                color: _recolorSrc,
                label: '源色',
                onPick: () async {
                  final picked = await ColorPickerDialog.show(context,
                      initialColor: _recolorSrc, title: '要替换的源色');
                  if (picked != null) {
                    _refreshUi(() {
                      _recolorSrc = picked;
                      _recomputeRecolorMask();
                    });
                  }
                },
              ),
              TextButton(
                key: const Key('manual_recolor_use_brush'),
                onPressed: () => _refreshUi(() {
                  _recolorSrc = _brush;
                  _recomputeRecolorMask();
                }),
                child: const Text('用画笔色作源色', style: TextStyle(fontSize: 11)),
              ),
              _miniColor(
                c: c,
                key: const Key('manual_recolor_dst'),
                color: _recolorDst,
                label: '目标色',
                onPick: () async {
                  final picked = await ColorPickerDialog.show(context,
                      initialColor: _recolorDst, title: '换成的新颜色');
                  if (picked != null) {
                    _refreshUi(() {
                      _recolorDst = picked;
                      _recomputeRecolorMask();
                    });
                  }
                },
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('色相容差', style: TextStyle(fontSize: 11.5, color: c.muted)),
                  SizedBox(
                    width: 120,
                    child: Slider(
                      key: const Key('manual_recolor_hue'),
                      value: _recolorHue.clamp(5, 60),
                      min: 5,
                      max: 60,
                      onChanged: (v) => _refreshUi(() {
                        _recolorHue = v;
                        _recomputeRecolorMask();
                      }),
                    ),
                  ),
                  Text(_recolorHue.round().toString(),
                      style: TextStyle(fontSize: 11, color: c.text)),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('饱和容差', style: TextStyle(fontSize: 11.5, color: c.muted)),
                  SizedBox(
                    width: 110,
                    child: Slider(
                      key: const Key('manual_recolor_sat'),
                      value: _recolorSat.clamp(0.05, 0.5),
                      min: 0.05,
                      max: 0.5,
                      onChanged: (v) => _refreshUi(() {
                        _recolorSat = v;
                        _recomputeRecolorMask();
                      }),
                    ),
                  ),
                ],
              ),
              FilterChip(
                key: const Key('manual_recolor_limit'),
                label: const Text('限当前视图', style: TextStyle(fontSize: 11.5)),
                selected: _recolorLimitFocus,
                visualDensity: VisualDensity.compact,
                onSelected: (v) => _refreshUi(() {
                  _recolorLimitFocus = v;
                  _recomputeRecolorMask();
                }),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  '预览：将替换 $_recolorCount 格（画布高亮处）',
                  key: const Key('manual_recolor_count'),
                  style: TextStyle(
                      fontSize: 11.5,
                      color: _recolorCount > 0 ? c.grass : c.muted),
                ),
              ),
              TextButton(
                key: const Key('manual_recolor_exact'),
                onPressed: _applyExactReplace,
                child: const Text('精确替换同色', style: TextStyle(fontSize: 11.5)),
              ),
              FilledButton(
                key: const Key('manual_recolor_apply'),
                onPressed: _applyRecolorPanel,
                style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact),
                child: const Text('应用替换', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  PaintRegion? _regionForSelection() {
    final mask = _selectionMask;
    if (mask == null) return null;
    final b = selectionBounds(mask);
    if (b == null) return null;
    for (final r in kBaseRegions) {
      final rect = UvRect(r.x, r.y, r.w, r.h);
      if (rect.x <= b.x &&
          rect.y <= b.y &&
          rect.right >= b.right &&
          rect.bottom >= b.bottom) {
        return r;
      }
    }
    return null;
  }

  void _pasteClipboard() {
    final clip = _clipboard;
    if (clip == null || _showOriginal) return;
    if (!_ensureEditable()) return;
    _pushUndo();
    _refreshUi(() {
      final out = pasteSelection(_pixels, clip);
      if (countMask(out) > 0) _selectionMask = out;
      _statusHint = '已粘贴 ${countMask(out)} 格';
      _afterEdit(preview: false);
    });
    _refreshPreview(only: _layer);
  }

  void _copySelectionToOpposite() {
    final srcReg = _regionForSelection();
    final mask = _selectionMask;
    if (srcReg == null || mask == null) {
      _refreshUi(() => _statusHint = '先把选区完整放在一个部位面内（如右臂·前）再复制到对侧');
      return;
    }
    final oppName = _oppositeRegionName(srcReg.name);
    if (oppName == null) {
      _refreshUi(() => _statusHint = '「${srcReg.name}」没有对侧部位');
      return;
    }
    final tgtReg = _regionByName(oppName);
    if (tgtReg == null) return;
    _selectionAction(() {
      final out = copySelectionToRegion(
        _pixels,
        mask,
        source: UvRect(srcReg.x, srcReg.y, srcReg.w, srcReg.h),
        target: UvRect(tgtReg.x, tgtReg.y, tgtReg.w, tgtReg.h),
      );
      if (countMask(out) > 0) _selectionMask = out;
      _statusHint = '已镜像复制「${srcReg.name}」到「${tgtReg.name}」';
    });
  }

  Widget _selButton(McColors c, String key, String label, VoidCallback? onTap,
      {IconData? icon}) {
    return OutlinedButton.icon(
      key: Key(key),
      onPressed: onTap,
      icon: icon == null ? const SizedBox.shrink() : Icon(icon, size: 14),
      label: Text(label, style: const TextStyle(fontSize: 11)),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 32),
      ),
    );
  }

  Widget _buildSelectionBar(McColors c) {
    final mask = _selectionMask;
    final n = mask == null ? 0 : countMask(mask);
    final enabled = mask != null && !_showOriginal;
    final canOpposite = _regionForSelection() != null &&
        _oppositeRegionName(_regionForSelection()!.name) != null;
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            n > 0
                ? '选区：$n 格 · 选框内拖动可移动；Esc 取消；Delete 清除像素'
                : '拖动创建选区：选框=矩形，套索=自由多边形',
            style: TextStyle(fontSize: 11.5, color: n > 0 ? c.grass : c.muted),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _selButton(c, 'manual_sel_copy', '复制', enabled
                  ? () {
                      final clip = copySelection(_pixels, mask);
                      _refreshUi(() {
                        _clipboard = clip;
                        _statusHint = '已复制选区';
                      });
                    }
                  : null, icon: Icons.copy),
              _selButton(c, 'manual_sel_cut', '剪切', enabled
                  ? () => _selectionAction(() {
                        _clipboard = copySelection(_pixels, mask);
                        clearSelectionPixels(_pixels, mask);
                        _selectionMask = null;
                        _statusHint = '已剪切选区';
                      })
                  : null, icon: Icons.content_cut),
              _selButton(c, 'manual_sel_paste', '粘贴',
                  _clipboard != null && !_showOriginal ? _pasteClipboard : null,
                  icon: Icons.content_paste),
              _selButton(c, 'manual_sel_flip_h', '左右翻转', enabled
                  ? () => _selectionAction(() => flipSelection(_pixels, mask,
                      horizontal: true))
                  : null, icon: Icons.flip),
              _selButton(c, 'manual_sel_flip_v', '上下翻转', enabled
                  ? () => _selectionAction(() => flipSelection(_pixels, mask,
                      horizontal: false))
                  : null, icon: Icons.swap_vert),
              _selButton(c, 'manual_sel_mirror', '镜像复制', enabled
                  ? () => _selectionAction(() {
                        final out = mirrorSelectionCopy(
                            _pixels, mask, _viewBounds);
                        _selectionMask = out;
                      })
                  : null, icon: Icons.auto_fix_high),
              _selButton(c, 'manual_sel_opposite', '复制到对侧', canOpposite && !_showOriginal
                  ? _copySelectionToOpposite
                  : null, icon: Icons.compare_arrows),
              _selButton(c, 'manual_sel_fill', '填充选区', enabled
                  ? () => _selectionAction(
                      () => fillSelection(_pixels, mask, _brush))
                  : null, icon: Icons.format_color_fill),
              _selButton(c, 'manual_sel_delete', '清除像素', enabled
                  ? () => _selectionAction(
                      () => clearSelectionPixels(_pixels, mask))
                  : null, icon: Icons.backspace_outlined),
              _selButton(c, 'manual_sel_clear', '取消选区', mask != null
                  ? _clearSelection
                  : null, icon: Icons.close),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildViewControls(McColors c) {
    final opts = <(int, String, Key)>[
      (0, '全部', const Key('manual_view_all')),
      (1, '只看内层', const Key('manual_view_inner')),
      (2, '只看外层', const Key('manual_view_outer')),
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('UV 视图', style: TextStyle(fontSize: 12, color: c.muted)),
        for (final (v, label, key) in opts)
          ChoiceChip(
            key: key,
            label: Text(label, style: const TextStyle(fontSize: 11)),
            selected: _layerView == v,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => _refreshUi(() => _layerView = v),
          ),
        FilterChip(
          key: const Key('manual_show_seams'),
          label: const Text('UV 接缝', style: TextStyle(fontSize: 11)),
          selected: _showSeams,
          visualDensity: VisualDensity.compact,
          onSelected: (v) => _refreshUi(() => _showSeams = v),
        ),
        FilterChip(
          key: const Key('manual_cross_face'),
          label: const Text('跨面续笔', style: TextStyle(fontSize: 11)),
          tooltip: '聚焦单面时，笔拖出边缘自动续到同一立方体的相邻面（画笔/橡皮/明暗）',
          selected: _crossFace,
          visualDensity: VisualDensity.compact,
          onSelected: (v) => _refreshUi(() => _crossFace = v),
        ),
      ],
    );
  }
}
