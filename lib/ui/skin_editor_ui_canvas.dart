// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _SkinEditorPageState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'skin_editor_page.dart';

extension _SkinEditorCanvasUi on _SkinEditorPageState {
  Widget _editorTabs(McColors c) {
    Widget tab(String label, bool active, {SkinEditResult? result}) => InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: result == null
              ? null
              : () => _leaveEditor(result),
          child: Container(
            padding: const EdgeInsets.fromLTRB(14, 8, 14, 9),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: active ? c.grass : Colors.transparent,
                  width: 2,
                ),
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                color: active ? c.grassDeep : c.text2,
              ),
            ),
          ),
        );
    return Container(
      color: c.page,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      child: Row(
        children: [
          tab('账户', false, result: kSkinEditNavAccount),
          tab('皮肤库', false, result: kSkinEditNavLibrary),
          tab('编辑外观', true),
          tab('皮肤工坊', false, result: kSkinEditNavCraft),
          const Spacer(),
          if (_undo.isNotEmpty)
            Text(
              '草稿已自动保存',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
        ],
      ),
    );
  }

  Widget _buildCanvasColumn(McColors c, BoxConstraints cons) {
    final side = (cons.maxWidth >= 760
            ? (cons.maxWidth * 0.36)
            : (cons.maxWidth - 32))
        .clamp(180.0, 380.0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFFF8FBFF), Color(0xFFEAF4FF), Color(0xFFD3E8FC)],
            ),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white, width: 1.2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text(
                    '编辑预览',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF1F3850),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      _showOriginal
                          ? '原图对比（只读）'
                          : '实时 2D 正反面 · 外层与披风同步编辑',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: Color(0xFF6B859E),
                      ),
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Text(
                      '2D 正反面实时预览',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF2F5F96),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SkinEditPreview(
                skinPng: _previewPng,
                capePng: _capePreviewPng,
                cacheKey: _previewKey,
                slim: _model == SkinModel.slim,
                name: _skinName.isEmpty ? '编辑中的皮肤' : _skinName,
                figureHeight: 230,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 14, 14, 14),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: c.line2.withValues(alpha: 0.7)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _sectionLabel(c, Icons.layers, '编辑图层'),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(child: _layerChip(c, SkinEditLayer.skin)),
                  const SizedBox(width: 8),
                  Expanded(child: _layerChip(c, SkinEditLayer.cape)),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                _layer == SkinEditLayer.skin
                    ? '皮肤贴图 64×64，含内层本体与外层配件。'
                    : '披风贴图 64×32，编辑时会显示在下方预览的背面小人上。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
              ),
              const SizedBox(height: 14),
              _sectionLabel(c, Icons.colorize,
                  _showOriginal ? '画布 · 原图对比（只读）' : '画布 · 点一下取要改的颜色'),
              const SizedBox(height: 10),
              Center(child: _buildCanvas(c, side)),
              if (_undo.isNotEmpty) ...[
                const SizedBox(height: 10),
                SkinHistoryStrip(
                  snapshots: _historySnapshots,
                  onSelect: _restoreHistory,
                  bufferHeight: _layer.bufferRows,
                ),
              ],
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const Key('skin_edit_to_manual'),
                onPressed: _skinPixels == null || _busy
                    ? null
                    : _openManualPolish,
                icon: const Icon(Icons.draw_outlined, size: 18),
                label: const Text('去手绘微调（逐格画笔 / 选区）'),
                style: OutlinedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 40)),
              ),
              if (_layer == SkinEditLayer.skin) ...[
                const SizedBox(height: 12),
                _buildRegionJumper(c),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _layerChip(McColors c, SkinEditLayer layer) {
    final on = _layer == layer;
    final disabled = layer == SkinEditLayer.cape && _capePixels == null;
    return InkWell(
      key: Key('skin_edit_layer_${layer.name}'),
      onTap: disabled ? null : () => _switchLayer(layer),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: on
              ? c.diamond.withValues(alpha: 0.18)
              : disabled
                  ? c.card2.withValues(alpha: 0.5)
                  : c.card,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: on ? c.diamond : c.line),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(layer == SkinEditLayer.skin
                ? Icons.person_outline
                : Icons.flag_outlined,
                size: 15,
                color: on ? c.diamond : c.muted),
            const SizedBox(width: 6),
            Text(
              disabled ? '无披风' : layer.label,
              style: TextStyle(fontSize: 12, color: on ? c.diamond : c.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCanvas(McColors c, double side) {
    final region = _focus;
    final viewW = region?.w ?? 64;
    final viewH = region?.h ?? _layer.bufferRows;
    final cell = side / (viewW > viewH ? viewW : viewH);
    final shownPixels = _showOriginal
        ? (_layer == SkinEditLayer.cape ? _origCapePixels : _origSkinPixels)
        : _pixels;
    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(4),
      ),
      width: cell * viewW,
      height: cell * viewH,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) {
          final p = _toGrid(d.localPosition, cell, region);
          if (p != null) _pickSource(p.$1, p.$2);
        },
        child: RepaintBoundary(
          child: CustomPaint(
            painter: _EditorCanvasPainter(
              pixels: shownPixels,
              region: region,
              bufferHeight: _layer.bufferRows,
              gridLine: c.line.withValues(alpha: 0.35),
              focusRing: c.diamond,
              sourceColor: _sourceColor,
              previewMask: _showOriginal ? null : _recolorMask,
              previewColor: _targetColor,
            ),
          ),
        ),
      ),
    );
  }

  (int, int)? _toGrid(Offset local, double cell, PaintRegion? region) {
    final ox = region?.x ?? 0;
    final oy = region?.y ?? 0;
    final gx = (local.dx / cell).floor() + ox;
    final gy = (local.dy / cell).floor() + oy;
    if (gx < 0 || gy < 0 || gx >= 64 || gy >= _layer.bufferRows) return null;
    return (gx, gy);
  }

  Widget _buildRegionJumper(McColors c) {
    final all = <PaintRegion>[
      ...kBaseRegions,
      for (final e in kOuterBlocks.entries)
        PaintRegion('外层·${_cnPart(e.key)}', e.value[0], e.value[1],
            e.value[2] * 3, e.value[4], outer: true),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('限定部位', style: TextStyle(fontSize: 12, color: c.muted)),
            const SizedBox(width: 6),
            const Tooltip(
              message: kOuterLayerHint,
              child: Icon(Icons.info_outline, size: 14),
            ),
            const SizedBox(width: 8),
            if (_focus != null)
              TextButton.icon(
                key: const Key('skin_edit_focus_clear'),
                onPressed: () => setState(() {
                  _focus = null;
                  _recomputeMaskInSetState();
                }),
                icon: const Icon(Icons.fullscreen_exit, size: 15),
                label: const Text('全图', style: TextStyle(fontSize: 12)),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final r in all)
              Tooltip(
                message: r.outer ? kOuterLayerHint : '内层：角色本体。',
                child: InkWell(
                  key: Key('skin_edit_region_${r.name}'),
                  onTap: () => setState(() {
                    _focus = r;
                    _recomputeMaskInSetState();
                  }),
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: _focus?.name == r.name
                          ? c.diamond.withValues(alpha: 0.18)
                          : c.card,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: _focus?.name == r.name ? c.diamond : c.line,
                      ),
                    ),
                    child: Text(r.name,
                        style: TextStyle(
                            fontSize: 11,
                            color: r.outer ? c.grass : c.text)),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  String _cnPart(String key) => switch (key) {
        'head' => '帽子',
        'body' => '上身',
        'rightArm' => '右袖',
        'leftArm' => '左袖',
        'rightLeg' => '右裤',
        'leftLeg' => '左裤',
        _ => key,
      };
}
