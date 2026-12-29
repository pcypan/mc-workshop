// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _SkinEditorPageState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'skin_editor_page.dart';

extension _SkinEditorToolsUi on _SkinEditorPageState {
  Widget _buildTools(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_draft != null && !_dirty)
            Container(
              key: const Key('skin_edit_draft_banner'),
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.diamond.withValues(alpha: 0.6)),
              ),
              child: Row(
                children: [
                  Icon(Icons.restore, size: 16, color: c.diamond),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      draftBannerText(
                        savedAtMs: _draft!.savedAt,
                        hasCape: _draft!.hasCape,
                        kind: '换色草稿',
                      ),
                      style: TextStyle(fontSize: 12, color: c.text),
                    ),
                  ),
                  TextButton(
                    key: const Key('skin_edit_restore_draft'),
                    onPressed: _restoreDraft,
                    child: const Text('恢复草稿'),
                  ),
                  TextButton(
                    key: const Key('skin_edit_dismiss_draft'),
                    onPressed: () => setState(() => _draft = null),
                    child: const Text('忽略'),
                  ),
                ],
              ),
            ),
          _sectionLabel(c, Icons.folder_open, '1 · 载入皮肤'),
          const SizedBox(height: 10),
          Container(
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                Expanded(
                  child: _sourceChip(c, _LoadSource.library, Icons.library_books,
                      '皮肤库'),
                ),
                Expanded(
                  child: _sourceChip(
                      c, _LoadSource.folder, Icons.folder, '文件夹 PNG'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (_loadSource == _LoadSource.library) _buildLibraryPicker(c),
          if (_loadSource == _LoadSource.folder)
            OutlinedButton.icon(
              key: const Key('skin_edit_pick_folder'),
              onPressed: _busy ? null : () => _pickFromFolder(),
              icon: const Icon(Icons.folder_open, size: 18),
              label: const Text('选择皮肤 PNG 文件'),
              style: OutlinedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 44)),
            ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('skin_edit_pick_cape'),
            onPressed: _busy ? null : () => _pickFromFolder(cape: true),
            icon: const Icon(Icons.flag_outlined, size: 18),
            label: Text(_capePixels == null ? '追加披风 PNG（可选）' : '重新载入披风 PNG'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size(double.infinity, 40)),
          ),
          const SizedBox(height: 6),
          if (_pixels == null)
            Text('先从皮肤库或文件夹载入一张皮肤，就能开始换色。',
                style: TextStyle(fontSize: 12, color: c.muted, height: 1.5)),
          const SizedBox(height: 18),

          _sectionLabel(c, Icons.swap_horiz, '2 · 智能换色'),
          const SizedBox(height: 10),
          Text(
            '在画布上点一下要改的颜色（源色），再选目标颜色，点「应用换色」。'
            '全图同色系的像素会一起换，阴影和高光层次会保留。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.6),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _colorSwatch(c, '源色', _sourceColor, onTap: () {
                widget.onWarn?.call('请直接在画布上点一下要改的颜色');
              }),
              const SizedBox(width: 8),
              Icon(Icons.arrow_forward, size: 18, color: c.muted),
              const SizedBox(width: 8),
              _colorSwatch(c, '目标色', _targetColor, onTap: () async {
                final picked = await ColorPickerDialog.show(
                  context,
                  initialColor: _targetColor,
                  title: '换成的目标颜色',
                );
                if (picked != null) {
                  setState(() {
                    _targetColor = picked;
                    _recomputeMaskInSetState();
                  });
                }
              }),
            ],
          ),
          if (_dominants.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('主色（点一下设为源色，当前 ${_layer.label}）：',
                style: TextStyle(fontSize: 11.5, color: c.muted)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final d in _dominants.take(8))
                  InkWell(
                    key: Key('skin_edit_dom_${d.color.toARGB32()}'),
                    onTap: () => setState(() {
                      _showOriginal = false;
                      _sourceColor = d.color;
                      _recomputeMaskInSetState();
                    }),
                    borderRadius: BorderRadius.circular(5),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: d.color,
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: _sourceColor?.toARGB32() == d.color.toARGB32()
                              ? c.diamond
                              : c.line,
                          width: _sourceColor?.toARGB32() == d.color.toARGB32()
                              ? 2
                              : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Text('目标色自动色阶（点一下切换目标色）：',
              style: TextStyle(fontSize: 11.5, color: c.muted)),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (var i = 0; i < toneRampColors(_targetColor).length; i++)
                Tooltip(
                  message: '色阶 ${i + 1}/${toneRampColors(_targetColor).length}',
                  child: InkWell(
                    key: Key('skin_edit_ramp_$i'),
                    onTap: () => setState(() {
                      _targetColor = toneRampColors(_targetColor)[i];
                      _recomputeMaskInSetState();
                    }),
                    borderRadius: BorderRadius.circular(5),
                    child: Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: toneRampColors(_targetColor)[i],
                        borderRadius: BorderRadius.circular(5),
                        border: Border.all(
                          color: toneRampColors(_targetColor)[i]
                                      .toARGB32() ==
                                  _targetColor.toARGB32()
                              ? c.diamond
                              : c.line,
                          width: toneRampColors(_targetColor)[i]
                                      .toARGB32() ==
                                  _targetColor.toARGB32()
                              ? 2
                              : 1,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 14),
          _slider(c, '色相容差', _hueTolerance, 5, 60, (v) => setState(() {
                _hueTolerance = v;
                _recomputeMaskInSetState();
              })),
          _slider(c, '饱和容差', _saturationTolerance, 0.05, 0.5,
              (v) => setState(() {
                    _saturationTolerance = v;
                    _recomputeMaskInSetState();
                  })),
          FilterChip(
            key: const Key('skin_edit_limit_region'),
            avatar: const Icon(Icons.center_focus_strong, size: 14),
            label: const Text('只换当前部位（仅皮肤层）',
                style: TextStyle(fontSize: 12)),
            selected: _limitToRegion && _layer == SkinEditLayer.skin,
            visualDensity: VisualDensity.compact,
            onSelected: (v) => setState(() {
              _limitToRegion = v;
              _recomputeMaskInSetState();
            }),
          ),
          if (_capePixels != null && _layer == SkinEditLayer.skin)
            FilterChip(
              key: const Key('skin_edit_link_cape'),
              avatar: const Icon(Icons.flag_outlined, size: 14),
              label: const Text('披风同色系联动换色', style: TextStyle(fontSize: 12)),
              selected: _linkCapeRecolor,
              visualDensity: VisualDensity.compact,
              onSelected: (v) => setState(() => _linkCapeRecolor = v),
            ),
          const SizedBox(height: 8),
          Text(
            _sourceColor == null
                ? '先在画布上点取源色，这里会预览将被替换的格数。'
                : '预览：将替换 $_recolorCount 格（画布高亮处）',
            key: const Key('skin_edit_preview_count'),
            style: TextStyle(
                fontSize: 12,
                color: _recolorCount > 0 ? c.grass : c.muted,
                height: 1.5),
          ),
          const SizedBox(height: 8),
          FilledButton.icon(
            key: const Key('skin_edit_apply'),
            onPressed: _pixels == null || _sourceColor == null || _busy
                ? null
                : _applyRecolor,
            icon: const Icon(Icons.swap_horiz, size: 18),
            label: const Text('应用换色'),
            style: FilledButton.styleFrom(
                minimumSize: const Size(double.infinity, 44)),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('skin_edit_replace_exact'),
            onPressed: _pixels == null || _sourceColor == null || _busy
                ? null
                : _applyExactReplace,
            icon: const Icon(Icons.format_color_reset_outlined, size: 18),
            label: const Text('精确替换同色（不走容差）'),
            style: OutlinedButton.styleFrom(
                minimumSize: const Size(double.infinity, 40)),
          ),
          if (_status.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(_status,
                style: TextStyle(fontSize: 12, color: c.grass, height: 1.5)),
          ],
          if (_draftStatus.isNotEmpty && _dirty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(_draftStatus,
                  style: TextStyle(fontSize: 11, color: c.muted)),
            ),
          const SizedBox(height: 18),
          _sectionLabel(c, Icons.info_outline, '说明'),
          const SizedBox(height: 8),
          Text(
            '换色只在内存里改，导出后点右上「用这张」回到生成器，'
            '再点「保存并启用」才写入皮肤库。原皮肤不会被覆盖。'
            '肤色和衣服都是暖色时，建议开「只换当前部位」避免互伤；'
            '披风是独立图层，需单独切换后换色。',
            style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.6),
          ),
        ],
      );

  Widget _sectionLabel(McColors c, IconData icon, String text) => Row(
        children: [
          Icon(icon, size: 17, color: c.grass),
          const SizedBox(width: 8),
          Text(text,
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
        ],
      );

  Widget _sourceChip(McColors c, _LoadSource s, IconData icon, String label) {
    final on = _loadSource == s;
    return InkWell(
      key: Key('skin_edit_source_${s.name}'),
      onTap: () => setState(() => _loadSource = s),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: on ? c.diamond.withValues(alpha: 0.18) : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 15, color: on ? c.diamond : c.muted),
            const SizedBox(width: 6),
            Text(label,
                style: TextStyle(
                    fontSize: 12, color: on ? c.diamond : c.text)),
          ],
        ),
      ),
    );
  }

  Widget _buildLibraryPicker(McColors c) {
    if (_entries.isEmpty) {
      return Text('皮肤库还是空的，去「文件夹 PNG」选一张，或先在皮肤管理页导入。',
          style: TextStyle(fontSize: 12, color: c.muted, height: 1.5));
    }
    return Container(
      constraints: const BoxConstraints(maxHeight: 180),
      decoration: BoxDecoration(
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(8),
      ),
      child: WheelScrollView(
        axis: Axis.vertical,
        child: ListView.builder(
          primary: false,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: _entries.length,
          itemBuilder: (ctx, i) {
          final e = _entries[i];
          final on = _selectedEntry?.id == e.id;
          return ListTile(
            key: Key('skin_edit_entry_${e.id}'),
            dense: true,
            selected: on,
            leading: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.person_outline,
                    size: 18, color: on ? c.diamond : c.muted),
                if (e.capeFileName.isNotEmpty) ...[
                  const SizedBox(width: 2),
                  Icon(Icons.flag, size: 13, color: c.diamond),
                ],
              ],
            ),
            title: Text(e.name,
                style: TextStyle(fontSize: 12, color: c.text),
                maxLines: 1,
                overflow: TextOverflow.ellipsis),
            onTap: _busy ? null : () => _loadEntry(e),
          );
        },
        ),
      ),
    );
  }

  Widget _colorSwatch(McColors c, String label, Color? color,
      {required VoidCallback onTap}) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: c.line),
          ),
          child: Row(
            children: [
              Container(
                width: 28,
                height: 28,
                decoration: BoxDecoration(
                  color: color ?? c.card2,
                  borderRadius: BorderRadius.circular(5),
                  border: Border.all(color: c.line),
                ),
              ),
              const SizedBox(width: 8),
              Text(label, style: TextStyle(fontSize: 12, color: c.muted)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _slider(McColors c, String label, double value, double min, double max,
      ValueChanged<double> onChanged) {
    return Row(
      children: [
        SizedBox(
            width: 72,
            child: Text(label,
                style: TextStyle(fontSize: 11.5, color: c.muted))),
        Expanded(
          child: Slider(
            key: Key('skin_edit_slider_$label'),
            value: value.clamp(min, max),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
            width: 36,
            child: Text(value.toStringAsFixed(2),
                style: TextStyle(fontSize: 11, color: c.text))),
      ],
    );
  }
}
