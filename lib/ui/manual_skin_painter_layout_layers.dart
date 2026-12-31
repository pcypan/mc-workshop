// part of 同一 library：可直接访问 _ManualSkinPainterPageState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterLayoutLayers on _ManualSkinPainterPageState {
  /// 五期：图层面板 —— 新建 / 删除 / 上移 / 下移 / 合并 / 显隐 / 锁定 /
  /// 不透明度 / 切换活动层。绘制、选区、部件与换色只作用于活动层；
  /// 画布 / 3D / 草稿 / 导出都看全部可见层的合成结果。
  Widget _buildLayerPanel(McColors c) {
    final isSkin = _layer == SkinEditLayer.skin;
    final activeIdx = _activeSkinLayer;
    return Container(
      key: const Key('manual_layers_panel'),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
      decoration: BoxDecoration(
        color: c.card2.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line.withValues(alpha: 0.72)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.layers, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  isSkin
                      ? '绘制图层（共 ${_skinLayers.length}/$kMaxSkinLayers 层，自下而上合成；绘制只落在活动层）'
                      : '绘制图层只作用于皮肤层；当前在披风层（披风是独立单层）',
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
              ),
              TextButton.icon(
                key: const Key('manual_layer_add'),
                onPressed:
                    (isSkin && _skinLayers.length < kMaxSkinLayers)
                        ? _addSkinLayer
                        : null,
                icon: const Icon(Icons.add, size: 15),
                label: const Text('新建图层', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          // 顶层排最上面
          for (var i = _skinLayers.length - 1; i >= 0; i--) _layerRow(c, i),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const Key('manual_layer_up'),
                onPressed: (isSkin && activeIdx < _skinLayers.length - 1)
                    ? () => _moveActiveSkinLayer(1)
                    : null,
                icon: const Icon(Icons.arrow_upward, size: 14),
                label: const Text('上移', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                key: const Key('manual_layer_down'),
                onPressed:
                    (isSkin && activeIdx > 0) ? () => _moveActiveSkinLayer(-1) : null,
                icon: const Icon(Icons.arrow_downward, size: 14),
                label: const Text('下移', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                key: const Key('manual_layer_merge'),
                onPressed:
                    (isSkin && activeIdx > 0) ? _mergeActiveLayerDown : null,
                icon: const Icon(Icons.vertical_align_bottom, size: 14),
                label: const Text('合并到下层', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                key: const Key('manual_layer_delete'),
                onPressed: (isSkin && _skinLayers.length > 1)
                    ? _deleteActiveSkinLayer
                    : null,
                icon: const Icon(Icons.delete_outline, size: 14),
                label: const Text('删除活动层', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '导出时自动合成全部可见层，并把内层透明像素补成不透明（外层保持透明）。',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
        ],
      ),
    );
  }

  Widget _layerRow(McColors c, int i) {
    final l = _skinLayers[i];
    final isActive = i == _activeSkinLayer;
    return Container(
      key: Key('manual_layer_row_$i'),
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: isActive ? c.diamond.withValues(alpha: 0.12) : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
            color: isActive ? c.diamond : c.line.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          InkWell(
            key: Key('manual_layer_select_$i'),
            onTap: () => _setActiveSkinLayer(i),
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                      isActive
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 15,
                      color: isActive ? c.diamond : c.muted),
                  const SizedBox(width: 4),
                  Text(
                    l.name,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
                      color: isActive ? c.diamond : c.text,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            key: Key('manual_layer_vis_$i'),
            tooltip: l.visible ? '隐藏图层' : '显示图层',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            onPressed: () => _toggleLayerVisible(i),
            icon: Icon(l.visible ? Icons.visibility : Icons.visibility_off,
                size: 16, color: l.visible ? c.text : c.muted),
          ),
          IconButton(
            key: Key('manual_layer_lock_$i'),
            tooltip: l.locked ? '解锁图层' : '锁定图层',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            onPressed: () => _toggleLayerLocked(i),
            icon: Icon(l.locked ? Icons.lock : Icons.lock_open,
                size: 16, color: l.locked ? c.diamond : c.muted),
          ),
          SizedBox(
            width: 96,
            child: Slider(
              key: Key('manual_layer_opacity_$i'),
              value: l.opacity.clamp(0.1, 1.0),
              min: 0.1,
              max: 1.0,
              onChangeStart: (_) => _pushUndo(),
              onChanged: (v) => _setLayerOpacity(i, v),
            ),
          ),
          SizedBox(
            width: 34,
            child: Text('${(l.opacity * 100).round()}%',
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 10.5, color: c.muted)),
          ),
        ],
      ),
    );
  }
  Widget _chipToggle({
    required Key key,
    required String label,
    required bool on,
    required VoidCallback onTap,
  }) {
    final c = McColors.of(context);
    return InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(999),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: on
              ? c.diamond.withValues(alpha: 0.14)
              : c.card2.withValues(alpha: 0.72),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
              color: on
                  ? c.diamond.withValues(alpha: 0.82)
                  : c.line.withValues(alpha: 0.8)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
            color: on ? c.diamond : c.text2,
          ),
        ),
      ),
    );
  }

  Widget _manualLayerChip(McColors c, SkinEditLayer layer) {
    final on = _layer == layer;
    final disabled = layer == SkinEditLayer.cape && !_hasCape;
    return InkWell(
      key: Key('manual_layer_${layer.name}'),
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
}
