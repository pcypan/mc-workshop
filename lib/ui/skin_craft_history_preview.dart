part of 'skin_craft_page.dart';

extension _SkinCraftHistoryPreview on _SkinCraftPageState {
  /// 生成历史：横向缩略图，点选即回溯；「微调配色」走本地重绘不扣费。
  Widget _buildHistory(McColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.history, size: 14, color: c.muted),
            const SizedBox(width: 6),
            Text(
              '生成历史（${_history.length} 张）',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
            const Spacer(),
            TextButton.icon(
              key: const Key('skin_ai_3d'),
              onPressed: _busy || _skinPng == null ? null : _open3d,
              icon: const Icon(Icons.view_in_ar_outlined, size: 14),
              label: const Text('3D 预览'),
            ),
            TextButton.icon(
              key: const Key('skin_ai_tune'),
              onPressed: _busy || _historyIndex < 0
                  ? null
                  : () => _showTuneDialog(c),
              icon: const Icon(Icons.palette_outlined, size: 14),
              label: const Text('微调配色'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        WheelScrollView(
          axis: Axis.horizontal,
          extent: 72,
          scrollKey: const Key('skin_ai_history'),
          child: Row(
            children: [
              for (var i = 0; i < _history.length; i++)
                Builder(builder: (_) {
                  final r = _history[i];
                  final selected = i == _historyIndex;
                  return GestureDetector(
                    key: Key('skin_ai_history_$i'),
                    onTap: _busy ? null : () => _applyResult(i),
                    child: Container(
                      width: 64,
                      margin: const EdgeInsets.only(right: 8),
                      padding: const EdgeInsets.all(2),
                      decoration: BoxDecoration(
                        color: c.card2,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: selected ? c.grass : c.line2,
                          width: selected ? 2 : 1,
                        ),
                      ),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: Image.memory(
                          r.png,
                          fit: BoxFit.contain,
                          filterQuality: FilterQuality.none,
                        ),
                      ),
                    ),
                  );
                }),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '点缩略图可任挑本批候选、也能回溯历史；换一批与微调都会追加新记录，不覆盖旧图。',
          style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
        ),
        const SizedBox(height: 10),
      ],
    );
  }

  /// 配色微调弹窗：列出当前配方全部色键，改 hex 后本地重绘。
  Future<void> _showTuneDialog(McColors c) async {
    final result = _history[_historyIndex];
    final palette = Map<String, String>.from(result.recipe.palette);
    final controllers = <String, TextEditingController>{
      for (final entry in palette.entries)
        entry.key: TextEditingController(text: entry.value),
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('微调配色（本地重绘，不扣费）'),
        content: SizedBox(
          width: 420,
          height: 420,
          child: ListView(
            children: [
              Text(
                '当前配方：${result.recipe.name}。改颜色后点保存立即重绘，'
                '原结果保留在历史里。',
                style: TextStyle(fontSize: 12, color: c.muted, height: 1.4),
              ),
              const SizedBox(height: 10),
              for (final entry in palette.entries)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 110,
                        child: Text(
                          entry.key,
                          style: TextStyle(fontSize: 12, color: c.text),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: controllers[entry.key],
                          decoration: const InputDecoration(
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            key: const Key('skin_ai_tune_save'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('保存并重绘'),
          ),
        ],
      ),
    );
    for (final ctrl in controllers.values) {
      ctrl.dispose();
    }
    if (ok != true || !mounted) return;
    final overrides = <String, String>{};
    for (final entry in controllers.entries) {
      final v = entry.value.text.trim();
      if (v.isNotEmpty && v != palette[entry.key]) overrides[entry.key] = v;
    }
    if (overrides.isEmpty) return;
    await _tunePalette(overrides);
  }

  /// 与皮肤库大图预览（showSkinPreviewDialog）共用同一套 SkinFigure 渲染，
  /// 正反面 UV、slim/classic 体型、缩放与背景都完全一致。
  Widget _buildPreview(McColors c) {
    final model = _gender == CharacterGender.female
        ? SkinModel.slim
        : SkinModel.classic;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                '${model.label} · 正面 / 背面',
                style: TextStyle(fontSize: 12, color: c.muted),
              ),
              const SizedBox(width: 10),
              // 平面图看不出帽子顶面和外套悬空，3D 才能判断质感对不对。
              OutlinedButton.icon(
                key: const Key('skin_craft_3d'),
                onPressed: _busy || _skinPng == null ? null : _open3d,
                icon: const Icon(Icons.view_in_ar_outlined, size: 15),
                label: const Text('3D 预览'),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 30),
                  textStyle: const TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              SkinFigure(
                key: const Key('skin_craft_figure_front'),
                bytes: _skinPng,
                cacheKey: _skinCacheKey,
                model: model,
                showOuter: true,
                width: 96,
                height: 192,
              ),
              const SizedBox(width: 24),
              SkinFigure(
                key: const Key('skin_craft_figure_back'),
                bytes: _skinPng,
                cacheKey: _skinCacheKey,
                model: model,
                back: true,
                showOuter: true,
                width: 96,
                height: 192,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            '原始贴图（64×64 展开图）',
            style: TextStyle(fontSize: 12, color: c.muted),
          ),
          const SizedBox(height: 6),
          Container(
            width: 128,
            height: 128,
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line2),
            ),
            clipBehavior: Clip.antiAlias,
            child: _skinPng == null
                ? Icon(Icons.grid_on, size: 28, color: c.muted)
                : Image.memory(
                    _skinPng!,
                    fit: BoxFit.contain,
                    filterQuality: FilterQuality.none,
                  ),
          ),
          if (_capePng != null) ...[
            const SizedBox(height: 12),
            Text(
              '披风贴图（64×32 · 进游戏自动穿戴）',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
            const SizedBox(height: 6),
            Container(
              width: 160,
              height: 80,
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.line2),
              ),
              clipBehavior: Clip.antiAlias,
              child: Image.memory(
                _capePng!,
                fit: BoxFit.contain,
                filterQuality: FilterQuality.none,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Text(
            '预览为本地渲染，进游戏后光照与模型细节略有差异。',
            style: TextStyle(fontSize: 11, color: c.muted),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(McColors c, IconData icon, String text) => Row(
        children: [
          Icon(icon, size: 16, color: c.grass),
          const SizedBox(width: 8),
          Text(
            text,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: c.text),
          ),
        ],
      );
}
