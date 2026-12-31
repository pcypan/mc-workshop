part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterLayout on _ManualSkinPainterPageState {
  Widget _manualPanelShell(McColors c, Widget child) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: c.line2.withValues(alpha: 0.62)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0B24445F),
              blurRadius: 18,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: child,
      );

  Widget _manualPanelHeader(
    McColors c,
    IconData icon,
    String title, {
    String? subtitle,
    Widget? trailing,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: c.grassSoft.withValues(alpha: 0.72),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Icon(icon, size: 17, color: c.grassDeep),
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.2,
                  fontWeight: FontWeight.w800,
                  color: c.text,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11, height: 1.35, color: c.muted),
                ),
              ],
            ],
          ),
        ),
        ?trailing,
      ],
    );
  }

  Widget _manualGroup(
    McColors c, {
    required String title,
    required IconData icon,
    required List<Widget> children,
    Widget? trailing,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card2.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line.withValues(alpha: 0.72)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: c.grassDeep),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.2,
                    color: c.text2,
                  ),
                ),
              ),
              ?trailing,
            ],
          ),
          const SizedBox(height: 9),
          ...children,
        ],
      ),
    );
  }


  /// 效果图 14 宽屏三栏：左工具与颜色、中画布、右图层与实时预览。
  Widget _buildWideDesktop(McColors c, BoxConstraints cons) {
    final side = (cons.maxWidth * 0.30).clamp(320.0, 480.0).toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: _leftPanelCollapsed ? 50 : 360,
            child: _leftPanelCollapsed
                ? _manualPanelShell(
                    c,
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          key: const Key('manual_left_panel_expand'),
                          tooltip: '展开工具栏',
                          padding: EdgeInsets.zero,
                          constraints:
                              const BoxConstraints.tightFor(width: 26, height: 26),
                          icon: Icon(Icons.chevron_right,
                              size: 20, color: c.grass),
                          onPressed: () => _refreshUi(
                              () => _leftPanelCollapsed = false),
                        ),
                        const SizedBox(height: 10),
                        RotatedBox(
                          quarterTurns: 1,
                          child: Text(
                            '工具与颜色',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: c.text,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : SingleChildScrollView(
              child: _manualPanelShell(
                c,
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _manualPanelHeader(
                      c,
                      Icons.tune_rounded,
                      '工具与颜色',
                      subtitle: '绘制、取色、选区与换色都在这里',
                      trailing: IconButton(
                        key: const Key('manual_left_panel_collapse'),
                        tooltip: '收起工具栏',
                        padding: EdgeInsets.zero,
                        constraints:
                            const BoxConstraints.tightFor(width: 28, height: 28),
                        icon: Icon(Icons.chevron_left_rounded,
                            size: 20, color: c.muted),
                        onPressed: () => _refreshUi(
                            () => _leftPanelCollapsed = true),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                            child: _manualLayerChip(c, SkinEditLayer.skin)),
                        const SizedBox(width: 8),
                        Expanded(
                            child: _manualLayerChip(c, SkinEditLayer.cape)),
                      ],
                    ),
                    if (!_hasCape)
                      TextButton.icon(
                        key: const Key('manual_add_cape'),
                        onPressed: () =>
                            _refreshUi(() => _capePixels = newLayerBuffer()),
                        icon: const Icon(Icons.add, size: 15),
                        label: const Text('新建空白披风（64×32）',
                            style: TextStyle(fontSize: 12)),
                      ),
                    const SizedBox(height: 10),
                    _buildWideToolbar(c),
                    if (_brushAdvOpen &&
                        (_tool == PaintTool.brush ||
                            _tool == PaintTool.eraser ||
                            _tool == PaintTool.shade)) ...[
                      const SizedBox(height: 8),
                      _buildBrushAdvPanel(c),
                    ],
                    if (_recolorPanelOpen) ...[
                      const SizedBox(height: 10),
                      _buildRecolorPanel(c),
                    ],
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_draft != null && !_dirty)
                    Container(
                      key: const Key('manual_draft_banner'),
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: c.card2,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                            color: c.diamond.withValues(alpha: 0.6)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.restore, size: 16, color: c.diamond),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              draftBannerText(
                                savedAtMs: _draft!.savedAt,
                                layerCount: _draft!.layers.length,
                                hasCape: _draft!.hasCape,
                              ),
                              style: TextStyle(fontSize: 12, color: c.text),
                            ),
                          ),
                          TextButton(
                            key: const Key('manual_restore_draft'),
                            onPressed: _restoreDraft,
                            child: const Text('恢复草稿'),
                          ),
                          TextButton(
                            key: const Key('manual_dismiss_draft'),
                            onPressed: () => _refreshUi(() => _draft = null),
                            child: const Text('忽略'),
                          ),
                        ],
                      ),
                    ),
                  _manualPanelShell(
                    c,
                    Column(
                      children: [
                        _manualPanelHeader(
                          c,
                          Icons.grid_on_rounded,
                          '像素画布',
                          subtitle: _layer == SkinEditLayer.skin
                              ? '64×64 皮肤贴图 · 滚轮缩放，空格拖动'
                              : '64×32 披风贴图 · 与皮肤层一起保存',
                          trailing: Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 9, vertical: 5),
                            decoration: BoxDecoration(
                              color: c.grassSoft.withValues(alpha: 0.72),
                              borderRadius: BorderRadius.circular(999),
                            ),
                            child: Text(
                              _tool.label,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w800,
                                color: c.grassDeep,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(18),
                          decoration: BoxDecoration(
                            color: c.shell,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color: c.line.withValues(alpha: 0.72)),
                          ),
                          child: Center(
                            child: ValueListenableBuilder<int>(
                              valueListenable: _canvasTick,
                              builder: (_, _, _) => _buildCanvas(c, side),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
                            FilledButton.icon(
                              key: const Key('manual_3d_toggle'),
                              onPressed: () {
                                final next = !_show3dPanel;
                                _refreshUi(() {
                                  _show3dPanel = next;
                                  if (!next) {
                                    _paint3d = false;
                                    _paint3dHit = null;
                                  }
                                });
                                if (!next) {
                                  _view3dKey.currentState?.setPaintMode(false);
                                }
                              },
                              icon: Icon(
                                _show3dPanel
                                    ? Icons.brush
                                    : Icons.view_in_ar_outlined,
                                size: 15,
                              ),
                              label: const Text('3D 落点与涂画',
                                  style: TextStyle(fontSize: 11.5)),
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                minimumSize: const Size(0, 28),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                              ),
                            ),
                            _chipToggle(
                              key: const Key('manual_trace_toggle'),
                              label: '参考图描摹',
                              on: _tracePanelOpen,
                              onTap: () => _refreshUi(
                                  () => _tracePanelOpen = !_tracePanelOpen),
                            ),
                            if (_traceImage != null)
                              Text('底图已加载',
                                  style: TextStyle(fontSize: 11, color: c.muted)),
                          ],
                        ),
                        if (_tracePanelOpen) ...[
                          const SizedBox(height: 8),
                          _buildTracePanel(c),
                        ],
                        if (_show3dPanel) ...[
                          const SizedBox(height: 8),
                          _build3dPanel(c),
                        ],
                        const SizedBox(height: 10),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 8),
                          decoration: BoxDecoration(
                            color: c.card2.withValues(alpha: 0.78),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                                color: c.line.withValues(alpha: 0.65)),
                          ),
                          child: Row(
                            children: [
                              Icon(Icons.info_outline_rounded,
                                  size: 14, color: c.muted),
                              const SizedBox(width: 7),
                              Expanded(
                                child: ValueListenableBuilder<String>(
                                  valueListenable: _cursorText,
                                  builder: (_, text, _) => Text(
                                    text,
                                    key: const Key('manual_cursor_info'),
                                    style: TextStyle(
                                        fontSize: 11.5,
                                        color: c.text2,
                                        height: 1.35),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (_tool.isSelection || _selectionMask != null) ...[
                          const SizedBox(height: 8),
                          _buildSelectionBar(c),
                        ],
                        if (_lastPlacement?.part != null) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Text('微调刚贴的部件：',
                                  style: TextStyle(
                                      fontSize: 11.5, color: c.muted)),
                              IconButton(
                                key: const Key('manual_nudge_left'),
                                onPressed: () => _nudgeLastPlacement(-1, 0),
                                icon: const Icon(Icons.west, size: 17),
                                tooltip: '左移 1 格',
                                visualDensity: VisualDensity.compact,
                              ),
                              IconButton(
                                key: const Key('manual_nudge_up'),
                                onPressed: () => _nudgeLastPlacement(0, -1),
                                icon: const Icon(Icons.north, size: 17),
                                tooltip: '上移 1 格',
                                visualDensity: VisualDensity.compact,
                              ),
                              IconButton(
                                key: const Key('manual_nudge_down'),
                                onPressed: () => _nudgeLastPlacement(0, 1),
                                icon: const Icon(Icons.south, size: 17),
                                tooltip: '下移 1 格',
                                visualDensity: VisualDensity.compact,
                              ),
                              IconButton(
                                key: const Key('manual_nudge_right'),
                                onPressed: () => _nudgeLastPlacement(1, 0),
                                icon: const Icon(Icons.east, size: 17),
                                tooltip: '右移 1 格',
                                visualDensity: VisualDensity.compact,
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(11),
                    decoration: BoxDecoration(
                      color: c.grassSoft.withValues(alpha: 0.38),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: c.grass.withValues(alpha: 0.22)),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.lightbulb_outline_rounded,
                            size: 15, color: c.grassDeep),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _layer == SkinEditLayer.skin
                                ? '画布就是完整的 64×64 皮肤贴图。内层是角色本体，外层是帽子/外套那一圈半格厚的壳；左侧选工具和颜色，右侧看实时预览。'
                                : '当前画的是披风贴图（64×32）。披风是独立图层，画完切回皮肤层可继续画本体；两层会一起保存。',
                            style: TextStyle(
                                fontSize: 11.5,
                                color: c.text2,
                                height: 1.6),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: _manualPanelShell(
                c,
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _manualPanelHeader(
                      c,
                      Icons.layers_outlined,
                      '图层与实时预览',
                      subtitle: '模型效果、历史记录、图层与部件库',
                      trailing: (_draftStatus.isNotEmpty && _dirty)
                          ? Tooltip(
                              message: _draftStatus,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: c.grassSoft.withValues(alpha: 0.7),
                                  borderRadius: BorderRadius.circular(999),
                                ),
                                child: Text(
                                  '自动保存',
                                  style: TextStyle(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w700,
                                      color: c.grassDeep),
                                ),
                              ),
                            )
                          : null,
                    ),
                    const SizedBox(height: 12),
                    Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            c.grassSoft.withValues(alpha: 0.42),
                            c.diamond.withValues(alpha: 0.10),
                            c.card2,
                          ],
                        ),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                            color: c.line.withValues(alpha: 0.72)),
                      ),
                      padding: const EdgeInsets.fromLTRB(8, 10, 8, 6),
                      child: Column(
                        children: [
                          SkinEditPreview(
                            skinPng: _previewPng,
                            capePng: _capePreviewPng,
                            cacheKey: _previewKey,
                            slim: _model == SkinModel.slim,
                            name: '手绘皮肤',
                            figureHeight: 180,
                          ),
                        ],
                      ),
                    ),
                    if (_undo.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      SkinHistoryStrip(
                        snapshots: _historySnapshots,
                        onSelect: _restoreHistory,
                        bufferHeight: _layer.bufferRows,
                      ),
                    ],
                    const SizedBox(height: 12),
                    _buildLayerPanel(c),
                    const SizedBox(height: 12),
                    if (_layer == SkinEditLayer.skin) ...[
                      _buildRegionJumper(c),
                      const SizedBox(height: 12),
                      _buildPartShelf(c),
                      const SizedBox(height: 10),
                      _buildViewControls(c),
                    ],
                    if (_draftStatus.isNotEmpty && _dirty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(_draftStatus,
                            style: TextStyle(fontSize: 10.5, color: c.muted)),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(McColors c, IconData icon, String text) => Row(
        children: [
          Icon(icon, size: 17, color: c.grass),
          const SizedBox(width: 8),
          Text(text,
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
        ],
      );
}
