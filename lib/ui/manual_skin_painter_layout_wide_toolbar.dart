// part of 同一 library：可直接访问 _ManualSkinPainterPageState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterLayoutWideToolbar on _ManualSkinPainterPageState {
  Widget _buildWideToolbar(McColors c) {
    final showBrushSize = _tool != PaintTool.picker &&
        _tool != PaintTool.fill &&
        _tool != PaintTool.gradient &&
        !_tool.isSelection;

    final contextualChildren = <Widget>[
      if (showBrushSize)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('笔刷尺寸',
                style: TextStyle(fontSize: 12, color: c.muted)),
            const SizedBox(width: 8),
            for (final s in [1, 2, 3, 4])
              Padding(
                padding: const EdgeInsets.only(right: 5),
                child: ChoiceChip(
                  key: Key('manual_size_$s'),
                  label:
                      Text('$s', style: const TextStyle(fontSize: 12)),
                  selected: _brushSize == s,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) =>
                      _refreshUi(() => _brushSize = s),
                ),
              ),
          ],
        ),
      if (_tool == PaintTool.brush ||
          _tool == PaintTool.eraser ||
          _tool == PaintTool.shade)
        FilterChip(
          key: const Key('manual_brush_adv_toggle'),
          avatar: const Icon(Icons.tune, size: 14),
          label: const Text('高级笔刷', style: TextStyle(fontSize: 11.5)),
          selected: _brushAdvOpen,
          visualDensity: VisualDensity.compact,
          onSelected: (v) => _refreshUi(() => _brushAdvOpen = v),
        ),
      if (_tool == PaintTool.gradient) ...[
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('渐变类型',
                style: TextStyle(fontSize: 12, color: c.muted)),
            const SizedBox(width: 6),
            ChoiceChip(
              key: const Key('manual_gradient_linear'),
              label: const Text('线性', style: TextStyle(fontSize: 11.5)),
              selected: !_gradientRadial,
              visualDensity: VisualDensity.compact,
              onSelected: (_) =>
                  _refreshUi(() => _gradientRadial = false),
            ),
            const SizedBox(width: 5),
            ChoiceChip(
              key: const Key('manual_gradient_radial'),
              label: const Text('径向', style: TextStyle(fontSize: 11.5)),
              selected: _gradientRadial,
              visualDensity: VisualDensity.compact,
              onSelected: (_) =>
                  _refreshUi(() => _gradientRadial = true),
            ),
            const SizedBox(width: 8),
            FilterChip(
              key: const Key('manual_gradient_palette'),
              label:
                  const Text('限定主色板', style: TextStyle(fontSize: 11.5)),
              selected: _gradientPalette,
              visualDensity: VisualDensity.compact,
              onSelected: (v) => _refreshUi(() => _gradientPalette = v),
            ),
          ],
        ),
        SizedBox(
          width: double.infinity,
          child: Text(
            '主色 → 第二色 · 点画布应用；有选区只填选区，否则填当前 UV 面',
            style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
          ),
        ),
      ],
      if (_tool == PaintTool.shade)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('明暗方向',
                style: TextStyle(fontSize: 12, color: c.muted)),
            const SizedBox(width: 8),
            for (final d in ShadeDirection.values)
              Padding(
                padding: const EdgeInsets.only(right: 5),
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
              width: 112,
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
          label: const Text('只填当前 UV 面',
              style: TextStyle(fontSize: 11.5)),
          selected: _fillLimitFace,
          visualDensity: VisualDensity.compact,
          onSelected: (v) => _refreshUi(() => _fillLimitFace = v),
        ),
      ],
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _manualGroup(
          c,
          title: '绘制工具',
          icon: Icons.brush_rounded,
          children: [
            GridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: 3,
              mainAxisSpacing: 6,
              crossAxisSpacing: 6,
              childAspectRatio: 2.75,
              children: [
                for (final t in PaintTool.values) _toolChip(c, t, fill: true),
              ],
            ),
          ],
        ),
        const SizedBox(height: 10),
        _manualGroup(
          c,
          title: '颜色',
          icon: Icons.palette_outlined,
          children: [
            Wrap(
              spacing: 10,
              runSpacing: 10,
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
                  borderRadius: BorderRadius.circular(10),
                  child: Container(
                    width: 46,
                    height: 46,
                    decoration: BoxDecoration(
                      color: _brush,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: c.line2),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.08),
                          blurRadius: 8,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                  ),
                ),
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
                      if (picked != null) {
                        _refreshUi(() => _brush2 = picked);
                      }
                    },
                    borderRadius: BorderRadius.circular(9),
                    child: Container(
                      width: 34,
                      height: 46,
                      decoration: BoxDecoration(
                        color: _brush2,
                        borderRadius: BorderRadius.circular(9),
                        border: Border.all(color: c.line2),
                      ),
                    ),
                  ),
                ),
                IconButton.filledTonal(
                  key: const Key('manual_swap_colors'),
                  tooltip: '交换主色/第二色（X）',
                  onPressed: _swapBrushColors,
                  icon: const Icon(Icons.swap_vert_rounded, size: 18),
                ),
                if (_recentColors.isNotEmpty)
                  SizedBox(
                    width: double.infinity,
                    child: Wrap(
                      spacing: 5,
                      runSpacing: 5,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Text('最近',
                            style:
                                TextStyle(fontSize: 11, color: c.muted)),
                        for (final col in _recentColors)
                          InkWell(
                            key: Key(
                                'manual_swatch_${col.toARGB32()}'),
                            onTap: () => _refreshUi(() {
                              _brush = col;
                              if (_tool == PaintTool.picker ||
                                  _tool == PaintTool.eraser) {
                                _tool = PaintTool.brush;
                              }
                            }),
                            borderRadius: BorderRadius.circular(6),
                            child: Container(
                              width: 24,
                              height: 24,
                              decoration: BoxDecoration(
                                color: col,
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                  color: col.toARGB32() ==
                                          _brush.toARGB32()
                                      ? c.diamond
                                      : c.line,
                                  width: col.toARGB32() ==
                                          _brush.toARGB32()
                                      ? 2
                                      : 1,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
              ],
            ),
            if (_skinPalette.isNotEmpty) ...[
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: Wrap(
                  spacing: 5,
                  runSpacing: 5,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text('皮肤主色',
                        style: TextStyle(fontSize: 11, color: c.muted)),
                    for (final d in _skinPalette.take(8))
                      Tooltip(
                        message:
                            '#${(d.color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()} · ${d.count} 格',
                        child: InkWell(
                          key: Key(
                              'manual_skin_color_${d.color.toARGB32()}'),
                          onTap: () => _selectBrushColor(d.color),
                          borderRadius: BorderRadius.circular(5),
                          child: Container(
                            width: 22,
                            height: 22,
                            decoration: BoxDecoration(
                              color: d.color,
                              borderRadius: BorderRadius.circular(5),
                              border: Border.all(
                                color: d.color.toARGB32() ==
                                        _brush.toARGB32()
                                    ? c.diamond
                                    : c.line,
                                width: d.color.toARGB32() ==
                                        _brush.toARGB32()
                                    ? 2
                                    : 1,
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            Wrap(
              spacing: 7,
              runSpacing: 7,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton.icon(
                  key: const Key('manual_tone_ramp'),
                  onPressed: () => _refreshUi(() =>
                      _toneRamp = toneRampColors(_brush, steps: 5)),
                  icon: const Icon(Icons.gradient, size: 15),
                  label: const Text('生成色阶',
                      style: TextStyle(fontSize: 11.5)),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9),
                  ),
                ),
                for (var i = 0; i < _toneRamp.length; i++)
                  InkWell(
                    key: Key('manual_ramp_$i'),
                    onTap: () => _selectBrushColor(_toneRamp[i]),
                    borderRadius: BorderRadius.circular(5),
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: _toneRamp[i],
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(color: c.line),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
        if (contextualChildren.isNotEmpty) ...[
          const SizedBox(height: 10),
          _manualGroup(
            c,
            title: '当前工具参数',
            icon: Icons.tune_rounded,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 9,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: contextualChildren,
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        _manualGroup(
          c,
          title: '变换与历史',
          icon: Icons.auto_fix_high_rounded,
          children: [
            Wrap(
              spacing: 7,
              runSpacing: 7,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilterChip(
                  key: const Key('manual_recolor_toggle'),
                  avatar: const Icon(Icons.palette_outlined, size: 14),
                  label: const Text('按色系替换',
                      style: TextStyle(fontSize: 11.5)),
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
                Tooltip(
                  message:
                      '整图换色系：把与主色同色系的像素（含阴影/高光）换成第二色，保留明暗层次；容差沿用「按色系替换」面板',
                  child: OutlinedButton.icon(
                    key: const Key('manual_quick_recolor'),
                    onPressed: _quickRecolorFamily,
                    icon: const Icon(Icons.swap_horiz, size: 15),
                    label: const Text('整图换色',
                        style: TextStyle(fontSize: 11.5)),
                    style: OutlinedButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      padding:
                          const EdgeInsets.symmetric(horizontal: 9),
                    ),
                  ),
                ),
                FilterChip(
                  key: const Key('manual_mirror'),
                  avatar: const Icon(Icons.flip, size: 14),
                  label: const Text('左右镜像',
                      style: TextStyle(fontSize: 12)),
                  selected: _mirror,
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => _refreshUi(() => _mirror = v),
                ),
                IconButton.filledTonal(
                  key: const Key('manual_undo_bar'),
                  onPressed: _undo.isEmpty ? null : _undoStep,
                  icon: const Icon(Icons.undo, size: 18),
                  tooltip: '撤销（Ctrl+Z）',
                ),
                IconButton.filledTonal(
                  key: const Key('manual_redo_bar'),
                  onPressed: _redo.isEmpty ? null : _redoStep,
                  icon: const Icon(Icons.redo, size: 18),
                  tooltip: '重做（Ctrl+Y）',
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}
