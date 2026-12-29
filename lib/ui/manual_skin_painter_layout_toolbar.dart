// part of 同一 library：可直接访问 _ManualSkinPainterPageState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterLayoutToolbar on _ManualSkinPainterPageState {
  Widget _buildToolbar(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── 第一行：工具 ──
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final t in PaintTool.values)
                _toolChip(c, t),
            ],
          ),
          const SizedBox(height: 10),
          // ── 第二行：颜色 + 调色板 ──
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              InkWell(
                key: const Key('manual_color'),
                onTap: () async {
                  final picked = await ColorPickerDialog.show(
                    context,
                    initialColor: _brush,
                    title: '笔刷颜色',
                  );
                  if (picked != null) {
                    _refreshUi(() {
                      _brush = picked;
                      _rememberColor(picked);
                      if (_tool == PaintTool.picker ||
                          _tool == PaintTool.eraser) {
                        _tool = PaintTool.brush;
                      }
                    });
                  }
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: _brush,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.line),
                  ),
                ),
              ),
              // 第二颜色（背景色）：X 键与主色互换。
              Tooltip(
                message: '第二颜色（按 X 与主色互换）',
                child: InkWell(
                  key: const Key('manual_color2'),
                  onTap: () async {
                    final picked = await ColorPickerDialog.show(
                      context,
                      initialColor: _brush2,
                      title: '第二颜色（X 互换）',
                    );
                    if (picked != null) _refreshUi(() => _brush2 = picked);
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    width: 30,
                    height: 44,
                    decoration: BoxDecoration(
                      color: _brush2,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: c.line),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const Key('manual_swap_colors'),
                tooltip: '交换主色/第二色（X）',
                onPressed: _swapBrushColors,
                icon: const Icon(Icons.swap_vert, size: 18),
                visualDensity: VisualDensity.compact,
              ),
              // 最近用色：手绘时反复在两三个颜色之间切换，比每次开调色盘快得多。
              if (_recentColors.isNotEmpty)
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final col in _recentColors)
                      InkWell(
                        key: Key('manual_swatch_${col.toARGB32()}'),
                        onTap: () => _refreshUi(() {
                          _brush = col;
                          if (_tool == PaintTool.picker ||
                              _tool == PaintTool.eraser) {
                            _tool = PaintTool.brush;
                          }
                        }),
                        borderRadius: BorderRadius.circular(5),
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: col,
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                              color: col.toARGB32() == _brush.toARGB32()
                                  ? c.diamond
                                  : c.line,
                              width: col.toARGB32() == _brush.toARGB32()
                                  ? 2
                                  : 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 10),
          // ── 第三行：笔刷尺寸 / 明暗方向 / 开关 / 撤销重做 ──
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // 笔刷尺寸只在连续笔与形状工具上有效
              if (_tool != PaintTool.picker &&
                  _tool != PaintTool.fill &&
                  _tool != PaintTool.gradient &&
                  !_tool.isSelection)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('笔刷', style: TextStyle(fontSize: 12, color: c.muted)),
                    const SizedBox(width: 6),
                    for (final s in [1, 2, 3, 4])
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: ChoiceChip(
                          key: Key('manual_size_$s'),
                          label: Text('$s', style: const TextStyle(fontSize: 12)),
                          selected: _brushSize == s,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => _refreshUi(() => _brushSize = s),
                        ),
                      ),
                  ],
                ),
              // 四期：形状 / 不透明度 / 抖动收在可展开面板里，默认不占工具栏高度
              // （手绘页是纵向滚动的，工具栏多一行会把下方部件货架顶出首屏）。
              if (_tool == PaintTool.brush ||
                  _tool == PaintTool.eraser ||
                  _tool == PaintTool.shade)
                FilterChip(
                  key: const Key('manual_brush_adv_toggle'),
                  avatar: const Icon(Icons.tune, size: 14),
                  label: const Text('笔刷高级', style: TextStyle(fontSize: 11.5)),
                  selected: _brushAdvOpen,
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => _refreshUi(() => _brushAdvOpen = v),
                ),
              if (_tool == PaintTool.gradient) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('渐变', style: TextStyle(fontSize: 12, color: c.muted)),
                    const SizedBox(width: 4),
                    ChoiceChip(
                      key: const Key('manual_gradient_linear'),
                      label:
                          const Text('线性', style: TextStyle(fontSize: 11.5)),
                      selected: !_gradientRadial,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) =>
                          _refreshUi(() => _gradientRadial = false),
                    ),
                    const SizedBox(width: 4),
                    ChoiceChip(
                      key: const Key('manual_gradient_radial'),
                      label:
                          const Text('径向', style: TextStyle(fontSize: 11.5)),
                      selected: _gradientRadial,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) =>
                          _refreshUi(() => _gradientRadial = true),
                    ),
                  ],
                ),
                FilterChip(
                  key: const Key('manual_gradient_palette'),
                  label: const Text('限定主色板', style: TextStyle(fontSize: 11.5)),
                  selected: _gradientPalette,
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => _refreshUi(() => _gradientPalette = v),
                ),
                Text('主色 → 第二色 · 点画布应用（有选区只填选区，否则填当前 UV 面）',
                    style: TextStyle(fontSize: 11, color: c.muted)),
              ],
              if (_tool == PaintTool.shade)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('方向', style: TextStyle(fontSize: 12, color: c.muted)),
                    const SizedBox(width: 6),
                    for (final d in ShadeDirection.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: ChoiceChip(
                          key: Key('manual_shade_${d.name}'),
                          avatar: Icon(
                            d == ShadeDirection.darken
                                ? Icons.dark_mode
                                : Icons.light_mode,
                            size: 14,
                          ),
                          label: Text(
                            d == ShadeDirection.darken ? '加深' : '提亮',
                            style: const TextStyle(fontSize: 12),
                          ),
                          selected: _shadeDir == d,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => _refreshUi(() => _shadeDir = d),
                        ),
                      ),
                  ],
                ),
              if (_tool == PaintTool.fill) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('容差', style: TextStyle(fontSize: 12, color: c.muted)),
                    SizedBox(
                      width: 110,
                      child: Slider(
                        key: const Key('manual_fill_tolerance'),
                        value: _fillTolerance.clamp(0, 48),
                        min: 0,
                        max: 48,
                        onChanged: (v) =>
                            _refreshUi(() => _fillTolerance = v.roundToDouble()),
                      ),
                    ),
                    Text('${_fillTolerance.round()}',
                        style: TextStyle(fontSize: 11, color: c.text)),
                  ],
                ),
                FilterChip(
                  key: const Key('manual_fill_limit_face'),
                  label: const Text('只填当前 UV 面', style: TextStyle(fontSize: 11.5)),
                  selected: _fillLimitFace,
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => _refreshUi(() => _fillLimitFace = v),
                ),
              ],
              if (_skinPalette.isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('主色', style: TextStyle(fontSize: 11.5, color: c.muted)),
                    const SizedBox(width: 4),
                    for (final d in _skinPalette.take(8))
                      Padding(
                        padding: const EdgeInsets.only(right: 3),
                        child: Tooltip(
                          message:
                              '#${(d.color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()} · ${d.count} 格',
                          child: InkWell(
                            key: Key('manual_skin_color_${d.color.toARGB32()}'),
                            onTap: () => _selectBrushColor(d.color),
                            borderRadius: BorderRadius.circular(4),
                            child: Container(
                              width: 20,
                              height: 20,
                              decoration: BoxDecoration(
                                color: d.color,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: d.color.toARGB32() == _brush.toARGB32()
                                      ? c.diamond
                                      : c.line,
                                  width: d.color.toARGB32() == _brush.toARGB32()
                                      ? 2
                                      : 1,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              OutlinedButton.icon(
                key: const Key('manual_tone_ramp'),
                onPressed: () => _refreshUi(() =>
                    _toneRamp = toneRampColors(_brush, steps: 5)),
                icon: const Icon(Icons.gradient, size: 15),
                label: const Text('自动色阶', style: TextStyle(fontSize: 11.5)),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              for (var i = 0; i < _toneRamp.length; i++)
                InkWell(
                  key: Key('manual_ramp_$i'),
                  onTap: () => _selectBrushColor(_toneRamp[i]),
                  borderRadius: BorderRadius.circular(4),
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      color: _toneRamp[i],
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: c.line),
                    ),
                  ),
                ),
              FilterChip(
                key: const Key('manual_recolor_toggle'),
                avatar: const Icon(Icons.palette_outlined, size: 14),
                label: const Text('按色系替换', style: TextStyle(fontSize: 11.5)),
                selected: _recolorPanelOpen,
                visualDensity: VisualDensity.compact,
                onSelected: (v) {
                  _refreshUi(() {
                    _recolorPanelOpen = v;
                    if (v) _recolorSrc = _brush;
                    _recomputeRecolorMask();
                  });
                },
              ),
              // 二期②：一键把「当前色系」整图换成第二色（可撤销）。
              Tooltip(
                message: '整图换色系：把与主色同色系的像素（含阴影/高光）换成第二色，保留明暗层次；容差沿用「按色系替换」面板',
                child: OutlinedButton.icon(
                  key: const Key('manual_quick_recolor'),
                  onPressed: _quickRecolorFamily,
                  icon: const Icon(Icons.swap_horiz, size: 15),
                  label: const Text('整图换色系', style: TextStyle(fontSize: 11.5)),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
              ),
              // 镜像开关
              FilterChip(
                key: const Key('manual_mirror'),
                avatar: const Icon(Icons.flip, size: 14),
                label: const Text('左右镜像', style: TextStyle(fontSize: 12)),
                selected: _mirror,
                visualDensity: VisualDensity.compact,
                onSelected: (v) => _refreshUi(() => _mirror = v),
              ),
              // 撤销 / 重做（AppBar 里也有；这里放在工具栏方便就近点）
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: const Key('manual_undo_bar'),
                    onPressed: _undo.isEmpty ? null : _undoStep,
                    icon: const Icon(Icons.undo, size: 18),
                    tooltip: '撤销（Ctrl+Z）',
                    visualDensity: VisualDensity.compact,
                  ),
                  IconButton(
                    key: const Key('manual_redo_bar'),
                    onPressed: _redo.isEmpty ? null : _redoStep,
                    icon: const Icon(Icons.redo, size: 18),
                    tooltip: '重做（Ctrl+Y）',
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ],
          ),
        ],
      );
}
