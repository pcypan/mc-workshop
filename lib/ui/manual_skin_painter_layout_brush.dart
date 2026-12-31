// part of 同一 library：可直接访问 _ManualSkinPainterPageState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterLayoutBrush on _ManualSkinPainterPageState {
  /// 四期：笔刷增强（形状 / 不透明度 / 抖动）的可展开面板。
  Widget _buildBrushAdvPanel(McColors c) {
    return Container(
      key: const Key('manual_brush_adv_panel'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (_tool == PaintTool.brush || _tool == PaintTool.eraser)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('形状', style: TextStyle(fontSize: 12, color: c.muted)),
                const SizedBox(width: 4),
                for (final s in BrushShape.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: ChoiceChip(
                      key: Key('manual_shape_${s.name}'),
                      label:
                          Text(s.label, style: const TextStyle(fontSize: 11.5)),
                      selected: _brushShape == s,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _refreshUi(() => _brushShape = s),
                    ),
                  ),
              ],
            ),
          if (_tool == PaintTool.brush)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('不透明度',
                    style: TextStyle(fontSize: 12, color: c.muted)),
                SizedBox(
                  width: 110,
                  child: Slider(
                    key: const Key('manual_brush_opacity'),
                    value: _brushOpacity.clamp(0.1, 1.0),
                    min: 0.1,
                    max: 1.0,
                    divisions: 9,
                    onChanged: (v) => _refreshUi(() => _brushOpacity = v),
                  ),
                ),
                Text('${(_brushOpacity * 100).round()}%',
                    style: TextStyle(fontSize: 11, color: c.text)),
              ],
            ),
          if (_tool == PaintTool.brush || _tool == PaintTool.shade) ...[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('抖动', style: TextStyle(fontSize: 12, color: c.muted)),
                const SizedBox(width: 4),
                for (final d in DitherMode.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: ChoiceChip(
                      key: Key('manual_dither_${d.name}'),
                      label:
                          Text(d.label, style: const TextStyle(fontSize: 11.5)),
                      selected: _dither == d,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => _refreshUi(() => _dither = d),
                    ),
                  ),
              ],
            ),
            if (_dither != DitherMode.none)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('抖动密度',
                      style: TextStyle(fontSize: 12, color: c.muted)),
                  SizedBox(
                    width: 100,
                    child: Slider(
                      key: const Key('manual_dither_density'),
                      value: _ditherDensity.clamp(0.05, 0.95),
                      min: 0.05,
                      max: 0.95,
                      onChanged: (v) => _refreshUi(() => _ditherDensity = v),
                    ),
                  ),
                  Text('${(_ditherDensity * 100).round()}%',
                      style: TextStyle(fontSize: 11, color: c.text)),
                ],
              ),
          ],
          Text('形状作用于画笔/橡皮；不透明度按 source-over 混合，整条笔触只混一次；抖动用两色错位过渡，可配合明暗工具',
              style: TextStyle(fontSize: 11, color: c.muted)),
        ],
      ),
    );
  }

  /// 一个工具按钮。
  Widget _toolChip(McColors c, PaintTool t, {bool fill = false}) {
    final on = _tool == t;
    return InkWell(
      key: Key('manual_tool_${t.name}'),
      onTap: () => _selectTool(t),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: fill ? double.infinity : null,
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 7),
        decoration: BoxDecoration(
          color: on ? c.diamond.withValues(alpha: 0.14) : c.card,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color: on
                  ? c.diamond.withValues(alpha: 0.9)
                  : c.line.withValues(alpha: 0.75)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(t.icon, size: 15, color: on ? c.diamond : c.text2),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                t.label,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: on ? FontWeight.w800 : FontWeight.w600,
                  color: on ? c.diamond : c.text,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
