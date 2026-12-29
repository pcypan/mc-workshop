part of 'manual_skin_painter_page.dart';

extension _ManualSkinPainterShelf on _ManualSkinPainterPageState {
  /// 部件侧栏：类别切换 + 候选网格 + 落笔联想高亮。
  /// 候选按「当前部位是否适用 + 画笔色相接近」排序，匹配的加草绿边框。
  Widget _buildPartShelf(McColors c) {
    final pool = _partPool;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.auto_awesome_outlined, size: 16, color: c.grass),
            const SizedBox(width: 8),
            Text('部件联想 · 真实皮肤提取',
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
            const Spacer(),
            if (_statusHint.isNotEmpty)
              Flexible(
                child: Text(_statusHint,
                    style: TextStyle(fontSize: 10, color: c.grass),
                    overflow: TextOverflow.ellipsis),
              ),
          ],
        ),
        const SizedBox(height: 8),
        // 形态切换：贴片（透明不覆盖）/ 整面（整块替换）/ 联动壳（六面配套）。
        WheelScrollView(
          axis: Axis.horizontal,
          extent: 30,
          child: Row(
            children: [
              for (final mode in _PartMode.values)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    key: Key('manual_part_mode_${mode.name}'),
                    label: Text(
                      switch (mode) {
                        _PartMode.patch => '贴片',
                        _PartMode.panel => '整面替换',
                        _PartMode.shell => '联动壳',
                      },
                      style: const TextStyle(fontSize: 11),
                    ),
                    selected: _partMode == mode,
                    onSelected: (_) => _refreshUi(() {
                      _partMode = mode;
                      _selectedPart = null;
                      _selectedKit = null;
                      _clearRegionPending = false;
                      if (mode == _PartMode.panel) {
                        _partCategory = SkinPartCategory.headFace;
                      } else if (mode == _PartMode.patch &&
                          _partCategory.isPanel) {
                        _partCategory = SkinPartCategory.eye;
                      }
                    }),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        // 类别行（贴片/整面共用类别 chip；壳用套装名）。
        // 改成 Wrap 自动折成两排：类别有 23 个，单行要横向滚动才能看全，
        // 两排一屏就能扫完，切类别不用先横向拖。chip 自带 right:6 间距。
        Wrap(
          spacing: 0,
          runSpacing: 4,
          children: _categoryItems,
        ),
        const SizedBox(height: 8),
        if (pool == null)
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    _partPoolFailed
                        ? '部件池读取失败，绘制功能不受影响。'
                        : '部件池加载中…',
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              // 按钮常驻：池子没加载完也能看到（此时为禁用态）。
              _buildApplyButton(c),
            ],
          )
        else ...[
          Text(
            '${_partMode == _PartMode.shell ? "联动壳：帽/外套/外袖/外裤各六面从同一套皮肤挖出，贴入时六面成套换色（可撤销）。" : (_partMode == _PartMode.panel ? "整面替换：用真实皮肤的整块面替换当前面（全不透明，整块覆盖，可撤销）。" : (_activeRegion == null ? "在画布上落笔后，会按部位和当前颜色把最合适的部件标为推荐。" : "当前落笔部位：${_regionCn(_activeRegion!)} · 绿色描边为推荐，点一下贴入（可撤销）。"))}'
            ' 最前面「无」= 取消选择、不贴部件。',
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
          ),
          const SizedBox(height: 8),
          // 网格在左、确认按钮在右：把按钮放进右侧空白，和缩略图并排，
          // 不用再滚到网格下方才够得到。
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _PartGrid(
            layoutKey: Object.hash(_partMode, _partCategory, _shellName),
            itemCount: (_partMode == _PartMode.shell
                    ? pool.shells(_shellName).length
                    : _orderedParts(pool).length) +
                1,
            itemBuilder: (ctx, i) {
              // 第 0 格固定为"无"：取消当前选择，不贴任何部件。
              if (i == 0) {
                return _noneSlot(
                  c: c,
                  selected: _clearRegionPending,
                  onTap: () => _refreshUi(() {
                    // 点「无」= 进入「清除当前部位部件贴图」待确认态，
                    // 再点确认按钮才真正清除。普通未选中不会误触清除。
                    _selectedPart = null;
                    _selectedKit = null;
                    _clearRegionPending = true;
                  }),
                );
              }
              final index = i - 1;
              final bool recommended;
              final bool selected;
              final Widget thumb;
              final String label;
              late final _PartDragData dragData;
              if (_partMode == _PartMode.shell) {
                final kit = pool.shells(_shellName)[index];
                selected = _selectedKit?.id == kit.id;
                recommended = false;
                label = kit.id.split('_').last;
                dragData = _PartDragData(
                    kit: kit, shellName: _shellName, key: 'kit_${kit.id}');
                thumb = kit.faces.isEmpty
                    ? const SizedBox()
                    : CustomPaint(
                        // 无 child 时尺寸取 constraints.constrain(preferredSize)，
                        // Expanded 给的宽度是宽松约束会塌成 0，缩略图就空白了。
                        size: Size.infinite,
                        painter: _KitThumbPainter(
                          face: kit.faces.first,
                          pixels: kit.faces.first.pixels,
                          color: _brush.toARGB32(),
                        ),
                      );
              } else {
                final p = _orderedParts(pool)[index];
                recommended = _isRecommended(p);
                selected = _selectedPart?.id == p.id;
                label = recommended ? '推荐' : p.id.split('_').last;
                dragData = _PartDragData(part: p, key: p.id);
                thumb = CustomPaint(
                  size: Size.infinite,
                  painter: _PartThumbPainter(
                    part: p,
                    color: _brush.toARGB32(),
                    mirror: _partMirror,
                  ),
                );
              }
              Widget buildTile() => GestureDetector(
                    key: Key('manual_part_slot_$index'),
                    // deferToChild 只有点到文字/图标才算命中，格子空白处点不动；
                    // opaque 让整格 68×72 都是可点区域。
                    behavior: HitTestBehavior.opaque,
                    onTap: () => _refreshUi(() {
                      if (_partMode == _PartMode.shell) {
                        _selectedKit = pool.shells(_shellName)[index];
                      } else {
                        _selectedPart = _orderedParts(pool)[index];
                      }
                      _clearRegionPending = false;
                    }),
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: selected
                            ? c.diamond.withValues(alpha: 0.18)
                            : c.card2,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: selected
                              ? c.diamond
                              : (recommended ? c.grass : c.line2),
                          width: selected || recommended ? 2 : 1,
                        ),
                      ),
                      child: Column(
                        children: [
                          Expanded(child: thumb),
                          Text(
                            label,
                            style: TextStyle(
                                fontSize: 9,
                                color: recommended ? c.grass : c.muted),
                          ),
                        ],
                      ),
                    ),
                  );
              // 长按拖到画布上可按落点贴入；普通点选仍走 onTap。
              return LongPressDraggable<_PartDragData>(
                data: dragData,
                delay: const Duration(milliseconds: 280),
                feedback: Material(
                  color: Colors.transparent,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: c.card,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: c.diamond),
                    ),
                    child: Text('拖到画布放置 · $label',
                        style: TextStyle(fontSize: 11, color: c.text)),
                  ),
                ),
                childWhenDragging: Opacity(opacity: 0.35, child: buildTile()),
                child: buildTile(),
              );
            },
                ), // _PartGrid
              ), // Expanded
              const SizedBox(width: 12),
              _buildApplyButton(c),
            ],
          ),
        ],
      ],
    );
  }

  /// 部件区确认按钮：贴入部件 / 点「无」后清除当前部位部件贴图。
  /// 按文案自适应、收紧到内容宽度，不横贯整行。
  Widget _buildApplyButton(McColors c) => FilledButton.icon(
        key: const Key('manual_part_apply'),
        onPressed: _canApplyPart && !_busyForPart ? _onApplyTap : null,
        icon: Icon(
          _clearRegionPending
              ? Icons.cleaning_services_outlined
              : Icons.add_photo_alternate_outlined,
          size: 16,
        ),
        label: Text(_applyLabel),
        style: FilledButton.styleFrom(
            minimumSize: const Size(160, 34),
            padding: const EdgeInsets.symmetric(horizontal: 16)),
      );

  /// 货架第 0 格"无"：点它取消当前部件/联动壳选择，表示不贴任何部件。
  Widget _noneSlot({
    required McColors c,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      key: const Key('manual_part_slot_none'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: selected ? c.diamond.withValues(alpha: 0.18) : c.card2,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected ? c.diamond : c.line2,
            width: selected ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.block_outlined,
                size: 20, color: selected ? c.diamond : c.muted),
            const SizedBox(height: 2),
            Text('无',
                style: TextStyle(
                    fontSize: 10,
                    color: selected ? c.diamond : c.muted)),
          ],
        ),
      ),
    );
  }

  /// 侧栏忙标识：部件贴入走 _refreshPreview，复用 _saving 避免并发。
  bool get _busyForPart => _saving;

  bool get _partHasSelection => switch (_partMode) {
        _PartMode.shell => _selectedKit != null,
        _ => _selectedPart != null,
      };

  /// 确认按钮可点：选中了部件，或点了「无」进入清除待确认态。
  bool get _canApplyPart => _clearRegionPending || _partHasSelection;

  /// 确认按钮的实际动作：清除态走按部位清除，否则正常贴入。
  Future<void> _onApplyTap() =>
      _clearRegionPending ? _clearRegionParts() : _applyPart();

  String get _applyLabel {
    if (_clearRegionPending) {
      return '清除「${_regionCn(_activeRegion ?? 'arms')}」部件贴图';
    }
    if (_partMode == _PartMode.shell) {
      return _selectedKit == null
          ? '先选一套联动壳'
          : '换「${_shellLabel(_selectedKit!.name)}」整套六面并着色';
    }
    if (_selectedPart == null) return '先点一个部件';
    final verb = _selectedPart!.category.isPanel ? '替换整面' : '贴入';
    return '$verb「${_selectedPart!.category.label}」并换成当前色';
  }

  /// 贴片模式只看非整面类别；整面模式只看整面类别。
  List<SkinPartCategory> get _visibleCategories => SkinPartCategory.values
      .where((c) => _partMode == _PartMode.panel ? c.isPanel : !c.isPanel)
      .toList(growable: false);

  /// 类别行 chip（壳名或部件类别 + 末尾镜像开关），供横向滚动容器按 index 取。
  List<Widget> get _categoryItems => [
        if (_partMode == _PartMode.shell)
          for (final name in _shellNames)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                key: Key('manual_part_cat_$name'),
                label:
                    Text(_shellLabel(name), style: const TextStyle(fontSize: 11)),
                selected: _shellName == name,
                onSelected: (_) => _refreshUi(() {
                  _shellName = name;
                  _selectedKit = null;
                  _clearRegionPending = false;
                }),
              ),
            )
        else
          for (final cat in _visibleCategories)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                key: Key('manual_part_cat_${cat.wire}'),
                label: Text(cat.label, style: const TextStyle(fontSize: 11)),
                selected: _partCategory == cat,
                onSelected: (_) => _refreshUi(() {
                  _partCategory = cat;
                  _selectedPart = null;
                  _clearRegionPending = false;
                }),
              ),
            ),
        FilterChip(
          key: const Key('manual_part_mirror'),
          label: const Text('镜像', style: TextStyle(fontSize: 11)),
          selected: _partMirror,
          onSelected: (v) => _refreshUi(() => _partMirror = v),
        ),
      ];

  static const List<String> _shellNames = [
    'hat', 'jacket', 'outerSleeve', 'pants',
    'baseRightArm', 'baseLeftArm', 'baseRightLeg', 'baseLeftLeg',
  ];

  String _shellLabel(String name) => switch (name) {
        'hat' => '帽子',
        'jacket' => '外套',
        'outerSleeve' => '外袖',
        'pants' => '外裤',
        'baseRightArm' => '整肢·右臂',
        'baseLeftArm' => '整肢·左臂',
        'baseRightLeg' => '整肢·右腿',
        'baseLeftLeg' => '整肢·左腿',
        _ => name,
      };

  String _regionCn(String r) => switch (r) {
        'head' => '头部',
        'body' => '上身',
        'arms' => '手臂',
        'legs' => '腿部',
        _ => r,
      };

  /// 当前聚焦部位对应的身体 wire（用于候选排序）。
  String? _focusRegionWire() {
    final f = _focus;
    if (f == null) return null;
    if (f.name.startsWith('头')) return 'head';
    if (f.name.startsWith('身')) return 'body';
    if (f.name.contains('臂')) return 'arms';
    if (f.name.contains('腿')) return 'legs';
    return null;
  }

  /// 当前类别部件：最近用过的置顶，其次匹配聚焦部位，再按色相接近画笔色。
  List<SkinPart> _orderedParts(SkinPartPool pool) {
    final list = List<SkinPart>.of(pool.get(_partCategory));
    final brushHue = HSLColor.fromColor(_brush).hue;
    final region = _focusRegionWire() ?? _activeRegion;
    int recentRank(SkinPart p) {
      final i = _recentPartIds.indexOf(p.id);
      return i < 0 ? 999 : i;
    }

    double hueGap(SkinPart p) {
      final d = (p.baseHue - brushHue).abs();
      return d > 180 ? 360 - d : d;
    }

    list.sort((a, b) {
      final ra = recentRank(a), rb = recentRank(b);
      if (ra != rb) return ra.compareTo(rb);
      if (region != null) {
        final aa = a.category.regions.contains(region) ? 0 : 1;
        final ab = b.category.regions.contains(region) ? 0 : 1;
        if (aa != ab) return aa.compareTo(ab);
      }
      return hueGap(a).compareTo(hueGap(b));
    });
    return list;
  }

  /// 是否推荐：部件适用当前落笔部位且色相与画笔接近。
  bool _isRecommended(SkinPart p) {
    final region = _activeRegion;
    if (region == null || !p.category.regions.contains(region)) return false;
    final brushHue = HSLColor.fromColor(_brush).hue;
    final gap = (p.baseHue - brushHue).abs();
    return (gap > 180 ? 360 - gap : gap) <= 40;
  }

  Widget _buildRegionJumper(McColors c) {
    // 部位按钮很多，横向滚动避免撑爆布局。
    final all = <PaintRegion>[
      ...kBaseRegions,
      for (final e in kOuterBlocks.entries)
        PaintRegion('外层·${_cnPart(e.key)}', e.value[0], e.value[1],
            e.value[2] + e.value[2] + e.value[2], e.value[4],
            outer: true),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('部位定位', style: TextStyle(fontSize: 12, color: c.muted)),
            const SizedBox(width: 6),
            const Tooltip(
              message: kOuterLayerHint,
              child: Icon(Icons.info_outline, size: 14),
            ),
            const SizedBox(width: 8),
            if (_focus != null)
              TextButton.icon(
                key: const Key('manual_focus_clear'),
                onPressed: () => _refreshUi(() => _focus = null),
                icon: const Icon(Icons.fullscreen_exit, size: 15),
                label: const Text('看全图', style: TextStyle(fontSize: 12)),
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
                  key: Key('manual_region_${r.name}'),
                  onTap: () => _refreshUi(() => _focus = r),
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
                    child: Text(
                      r.name,
                      style: TextStyle(
                        fontSize: 11,
                        color: r.outer ? c.grass : c.text,
                      ),
                    ),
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
