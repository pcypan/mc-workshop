// part of 同一 library：可直接访问 _ManualSkinPainterPageState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterLayoutPanels on _ManualSkinPainterPageState {
  /// 参考图描摹面板：垫图照着画，底图不进皮肤数据。
  Widget _buildTracePanel(McColors c) {
    final img = _traceImage;
    return Container(
      key: const Key('manual_trace_panel'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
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
              Icon(Icons.texture, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  img == null
                      ? '参考图描摹：垫一张图在画布下面照着画（不进导出、不进草稿）'
                      : '底图 $_traceImgW×$_traceImgH · 铺满当前画布，超出部分裁掉',
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
              ),
              TextButton.icon(
                key: const Key('manual_trace_pick'),
                onPressed: _pickTraceImage,
                icon: const Icon(Icons.add_photo_alternate, size: 15),
                label: Text(img == null ? '选图' : '换图',
                    style: const TextStyle(fontSize: 12)),
              ),
              if (img != null)
                IconButton(
                  key: const Key('manual_trace_clear'),
                  onPressed: _clearTrace,
                  tooltip: '移除底图',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close, size: 16),
                ),
            ],
          ),
          if (img != null) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Text('透明度', style: TextStyle(fontSize: 11.5, color: c.muted)),
                Expanded(
                  child: Slider(
                    key: const Key('manual_trace_opacity'),
                    value: _traceOpacity,
                    min: 0.10,
                    max: 0.90,
                    divisions: 16,
                    label: '${(_traceOpacity * 100).round()}%',
                    onChanged: (v) => _refreshUi(() => _traceOpacity = v),
                  ),
                ),
                Text('${(_traceOpacity * 100).round()}%',
                    style: TextStyle(fontSize: 11.5, color: c.muted)),
              ],
            ),
            Row(
              children: [
                Text('缩放', style: TextStyle(fontSize: 11.5, color: c.muted)),
                IconButton(
                  key: const Key('manual_trace_zoom_out'),
                  onPressed: () => _refreshUi(
                      () => _traceScale = (_traceScale * 0.9).clamp(0.4, 4.0)),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.zoom_out, size: 16),
                ),
                Text('${_traceScale.toStringAsFixed(2)}×',
                    style: TextStyle(fontSize: 11.5, color: c.muted)),
                IconButton(
                  key: const Key('manual_trace_zoom_in'),
                  onPressed: () => _refreshUi(
                      () => _traceScale = (_traceScale * 1.1).clamp(0.4, 4.0)),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.zoom_in, size: 16),
                ),
                const SizedBox(width: 4),
                _chipToggle(
                  key: const Key('manual_trace_flip'),
                  label: '水平翻转',
                  on: _traceFlip,
                  onTap: () => _refreshUi(() => _traceFlip = !_traceFlip),
                ),
                const SizedBox(width: 6),
                _chipToggle(
                  key: const Key('manual_trace_visible'),
                  label: _traceVisible ? '显示中' : '已隐藏',
                  on: _traceVisible,
                  onTap: () => _refreshUi(() => _traceVisible = !_traceVisible),
                ),
              ],
            ),
            Row(
              children: [
                TextButton(
                  key: const Key('manual_trace_align'),
                  onPressed: () => _refreshUi(() {
                    _traceScale = 1;
                    _traceOffset = Offset.zero;
                  }),
                  child: const Text('对齐到当前面', style: TextStyle(fontSize: 12)),
                ),
                TextButton(
                  key: const Key('manual_trace_sample'),
                  onPressed: () {
                    final colors = _traceColorsForCurrentFace();
                    _refreshUi(() => _traceSwatches = colors);
                    if (colors.isEmpty) {
                      widget.onWarn?.call('这张参考图在当前范围内取不到颜色。');
                    }
                  },
                  child: const Text('从参考图取色', style: TextStyle(fontSize: 12)),
                ),
                Expanded(
                  child: Text(
                    '上下左右用方向键微调：先点一下画布',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                ),
              ],
            ),
            if (_traceSwatches.isNotEmpty)
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final col in _traceSwatches)
                    InkWell(
                      onTap: () => _refreshUi(() {
                        _brush = col;
                        _rememberColor(col);
                      }),
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: col,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: c.line),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  /// 3D 落点面板：部件从货架长按拖到模型上，松手贴在命中的那一面里；
  /// 三期起也是 3D 涂画画布（左键在模型上落笔，右键拖动旋转）。
  Widget _build3dPanel(McColors c) {
    final hit = _drag3dHit;
    final note = _pick3dNote;
    final paintHit = _paint3dHit;
    final String noteText;
    if (hit != null) {
      noteText = '将贴入：${uvFaceAt(hit.gx, hit.gy, outer: hit.outer)?.label ?? ''} '
          '(${hit.gx}, ${hit.gy})';
    } else if (_paint3d && paintHit != null) {
      noteText = '3D 涂画：${uvFaceAt(paintHit.gx, paintHit.gy, outer: paintHit.outer)?.label ?? ''} '
          '(${paintHit.gx}, ${paintHit.gy}) · 右键拖动旋转';
    } else if (note.isNotEmpty) {
      noteText = note;
    } else if (_paint3d) {
      noteText = '3D 涂画中：左键在模型上落笔，右键拖动旋转，滚轮缩放';
    } else {
      noteText = '提示：打开「3D 涂画」可直接在模型上落笔；不开时把部件拖到模型上可贴入';
    }
    return Container(
      key: const Key('manual_3d_panel'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
            color: _paint3d ? c.diamond.withValues(alpha: 0.7) : c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.threed_rotation, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _paint3d
                      ? '3D 涂画中：左键落笔 · 右键旋转 · 滚轮缩放'
                      : '左键拖动旋转；把部件拖到模型上可贴入',
                  style: TextStyle(
                      fontSize: 11.5,
                      color: _paint3d ? c.diamond : c.muted),
                ),
              ),
              TextButton(
                key: const Key('manual_3d_outer'),
                onPressed: () async {
                  final next = !_view3dOuter;
                  await _view3dKey.currentState?.setOuter(next);
                  if (mounted) _refreshUi(() => _view3dOuter = next);
                },
                child: Text(_view3dOuter ? '外层·显示' : '外层·隐藏',
                    style: const TextStyle(fontSize: 12)),
              ),
              TextButton(
                key: const Key('manual_3d_selftest'),
                onPressed: () async {
                  final r = await _view3dKey.currentState?.selfTest() ?? '视图未就绪';
                  if (mounted) _refreshUi(() => _pick3dNote = '自检：$r');
                },
                child: const Text('自检', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilterChip(
                key: const Key('manual_3d_paint'),
                avatar: Icon(Icons.brush, size: 14, color: c.grass),
                label: Text(
                  '3D 涂画',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: c.grass),
                ),
                backgroundColor: c.grass.withValues(alpha: 0.12),
                side: BorderSide(color: c.grass.withValues(alpha: 0.45)),
                selected: _paint3d,
                selectedColor: c.diamond.withValues(alpha: 0.18),
                visualDensity: VisualDensity.compact,
                onSelected: (v) => _set3dPaint(v),
              ),
              Text(
                _paint3d
                    ? '当前工具：${_tool.label} · 笔刷 $_brushSize · 写满一笔可 Ctrl+Z 撤销'
                    : '开启后左键在模型上直接画（与 2D 画布逐格一致），右键拖动旋转',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ],
          ),
          const SizedBox(height: 6),
          DragTarget<_PartDragData>(
            onWillAcceptWithDetails: (d) => _layer == SkinEditLayer.skin,
            onMove: (d) => _hover3dDuringDrag(d.offset),
            onLeave: (_) {
              _view3dKey.currentState?.clearHover();
              if (mounted) _refreshUi(() => _drag3dHit = null);
            },
            onAcceptWithDetails: _dropOn3d,
            builder: (ctx, candidates, rejected) {
              return KeyedSubtree(
                key: _view3dBoxKey,
                child: IgnorePointer(
                  // 拖动经过时把 WebView 的指针通道关掉：它在收 pointermove，
                  // 不然一边拖部件模型一边跟着转，落点根本瞄不准。
                  ignoring: candidates.isNotEmpty,
                  child: Listener(
                    // 独占滚轮（与 2D 画布同一套路）：webview 插件把滚轮直接
                    // 转发给页面（不经 resolver），外层 Scrollable 又会经
                    // resolver 抢同一事件 → 鼠标停在 3D 上滚动时模型缩了、
                    // 整页也跟着滚走。这里空注册抢在 Scrollable 之前
                    // （resolver 只有第一个注册者生效），页面不再动；
                    // WebView 的缩放走插件的直接转发，不受影响。
                    onPointerSignal: (e) {
                      if (e is PointerScrollEvent) {
                        GestureBinding.instance.pointerSignalResolver
                            .register(e, (_) {});
                      }
                    },
                    child: SkinPaint3dView(
                    key: _view3dKey,
                    skinPng: _previewPng,
                    capePng: _capePreviewPng,
                    slim: _model == SkinModel.slim,
                    height: 340,
                    brushSize: _brushSize,
                    onPaint: _on3dPaint,
                    onUnavailable: (reason) {
                      if (mounted) {
                        _refreshUi(() {
                          _pick3dNote = '3D 落点不可用：$reason';
                          // WebView2 不可用：退掉涂画模式，2D 画布照常可用。
                          _paint3d = false;
                          _paint3dHit = null;
                        });
                      }
                    },
                  ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 6),
          Text(
            noteText,
            key: const Key('manual_3d_note'),
            style: TextStyle(
                fontSize: 11, color: _paint3d ? c.diamond : c.muted),
          ),
        ],
      ),
    );
  }
}
