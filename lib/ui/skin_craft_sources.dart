part of 'skin_craft_page.dart';

extension _SkinCraftSources on _SkinCraftPageState {
  Widget _buildCraftPreviewCard(McColors c) {
    final hasPreview = _skinPng != null;
    // 皮肤编辑 / 手绘页以路由压在上面时，本页不可见；主动释放内嵌 3D WebView，
    // 避免不可见的 WebView2 继续渲染和占用 GPU 拖慢上层编辑页。
    final visible = TickerMode.valuesOf(context).enabled;
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFFF8FBFF), Color(0xFFEAF4FF), Color(0xFFD3E8FC)],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white, width: 1.2),
        boxShadow: const [
          BoxShadow(
            color: Color(0x14355E8A),
            blurRadius: 22,
            offset: Offset(0, 10),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                '生成预览 · 3D',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF1F3850),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                hasPreview ? '拖动旋转 · 滚轮缩放' : '候选生成后在此展示',
                style: const TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w500,
                  color: Color(0xFF6B859E),
                ),
              ),
              const Spacer(),
              TextButton.icon(
                key: const Key('skin_craft_reset_view'),
                onPressed: hasPreview
                    ? () => _craftStageKey.currentState?.resetView()
                    : null,
                icon: const Icon(Icons.threed_rotation, size: 15),
                label: const Text('复位视角'),
                style: TextButton.styleFrom(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  foregroundColor: const Color(0xFF2F5F96),
                  backgroundColor: Colors.white.withValues(alpha: 0.82),
                  disabledForegroundColor: const Color(0xFF8FB4DA),
                  textStyle: const TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                    side: BorderSide(
                      color: Colors.white.withValues(alpha: 0.9),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Expanded(
            child: hasPreview && visible
                ? SkinCraftStage(
                    key: _craftStageKey,
                    skinPng: _skinPng!,
                    capePng: _capePng,
                    slim: _gender == CharacterGender.female,
                    name: _nameCtrl.text.trim().isEmpty
                        ? '新皮肤'
                        : _nameCtrl.text.trim(),
                    revision:
                        '${_skinCacheKey ?? ''}_${_skinPng!.length}_${_skinPng!.hashCode}',
                  )
                : hasPreview
                    ? const Center(
                        child: Text(
                          '3D 预览已暂停（返回后自动恢复）',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                            color: Color(0xFF6B859E),
                          ),
                        ),
                      )
                    : Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.auto_awesome_outlined,
                            size: 54,
                            color: const Color(0xFF8FB4DA).withValues(alpha: 0.8)),
                        const SizedBox(height: 14),
                        const Text(
                          '等待创作第一张皮肤',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF41698F),
                          ),
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          '在左侧输入描述或选择参考图，\n生成候选后会在这里实时预览。',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.6,
                            color: Color(0xFF6B859E),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
          if (!hasPreview) ...[
            const SizedBox(height: 8),
            const Center(
              child: Text(
                '生成或载入皮肤后，可拖动旋转、切换动作与 2D 正反面',
                style: TextStyle(fontSize: 11, color: Color(0xFF6B859E)),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _sourceTab(McColors c, _Source s, IconData icon, String label) {
    final selected = _source == s;
    return Padding(
      padding: const EdgeInsets.all(4),
      child: Material(
        color: selected ? c.card : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: _busy
              ? null
              : () {
                  _refreshUi(() {
                    _source = s;
                    _status = '';
                  });
                  _clearProgress();
                },
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12),
            alignment: Alignment.center,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: 17, color: selected ? c.grass : c.muted),
                const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                    color: selected ? c.text : c.muted,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ===== 皮肤编辑区 =====

  Widget _buildImageSource(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionLabel(c, Icons.swap_horiz, '皮肤编辑'),
          const SizedBox(height: 10),
          Text(
            '从皮肤库或文件夹载入现成皮肤，智能换色（同色系连阴影一起换），'
            '还能编辑披风、看实时 3D 预览。改完点「用这张」回来，'
            '在页面底部保存并启用。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.6),
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            key: const Key('skin_craft_edit_open'),
            onPressed: _busy ? null : _openSkinEditor,
            icon: const Icon(Icons.edit, size: 18),
            label: Text(_skinPng == null
                ? '打开皮肤编辑器（选皮肤库 / 文件夹里的 PNG）'
                : '打开皮肤编辑器（以当前皮肤为底图）'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 48),
            ),
          ),
          if (_skinPng != null) ...[
            const SizedBox(height: 12),
            Text(
              '当前已有皮肤${_capePng != null ? '（含披风）' : ''}；打开编辑器会以它为底图，'
              '不带走则直接打开空白选择。',
              style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5),
            ),
          ],
        ],
      );

  // ===== 手动绘制区 =====

  /// 打开手动绘制器：以当前预览的皮肤作底图（没有就从空白开始）。
  Future<void> _openManualPainter() async {
    final result = await Navigator.of(context).push<ManualPaintResult>(
      MaterialPageRoute<ManualPaintResult>(
        fullscreenDialog: true,
        builder: (_) => ManualSkinPainterPage(
          initialPng: _skinPng,
          initialCapePng: _capePng,
          initialModel: _gender.expectedModel,
          allowRecolorJump: true,
          onWarn: widget.onWarn,
        ),
      ),
    );
    if (result == null || !mounted) return;
    await _applySkinPng(result.png,
        updateCape: true, capePng: result.capePng);
    if (!mounted) return;
    _refreshUi(() => _status = '手动绘制完成'
        '${result.capePng != null ? '（含披风）' : ''}');
    // 「保存并去换色」：画完直接接皮肤编辑器，省得退回再找入口。
    if (result.openRecolor) await _openSkinEditor();
  }

  Widget _buildManualSource(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _sectionLabel(c, Icons.draw_outlined, '1 · 像素绘制器'),
          const SizedBox(height: 10),
          Text(
            '直接在 64×64 UV 画布上逐格画。有笔刷、橡皮、长按取色、撤销和部位定位；'
            '要改 AI 设计里哪一笔不对，这条路最快。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.6),
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            key: const Key('skin_craft_manual_open'),
            onPressed: _busy ? null : _openManualPainter,
            icon: const Icon(Icons.edit, size: 18),
            label: Text(_skinPng == null ? '打开绘制器（空白画布）' : '打开绘制器（以当前皮肤为底图）'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 48),
            ),
          ),
          const SizedBox(height: 8),
          if (_skinPng != null)
            Text(
              '当前已有绘制结果，再打开会以它为底图继续改。',
              style: TextStyle(fontSize: 11.5, color: c.grass, height: 1.5),
            ),
          const SizedBox(height: 20),
          _sectionLabel(c, Icons.person_outline, '2 · 角色性别'),
          const SizedBox(height: 10),
          _genderSelector(c),
          const SizedBox(height: 20),
          _sectionLabel(c, Icons.visibility_outlined, '3 · 预览'),
          const SizedBox(height: 10),
          _buildPreview(c),
        ],
      );

  // ===== AI 生成区：参考图 → 提示词 → 性别 → 生成 → 进度 → 预览 =====

  /// 参考图卡片：选图 / 显示识别结果 / 重识别 / 移除。
  ///
  /// 为什么把「识别结果」摊在界面上而不是藏着：配色对不对，用户一眼就能
  /// 判断；藏起来的话只能靠"生成完发现皮肤颜色不对"反推，代价是几十秒和
  /// 一次调用费。分区色小色块就是给人看这个的。
  Widget _buildReferenceCard(McColors c) {
    final image = _refImage;
    final analysis = _refAnalysis;
    return Container(
      key: const Key('skin_ai_reference'),
      padding: const EdgeInsets.fromLTRB(10, 6, 8, 6),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: image == null ? c.line2 : c.grass.withValues(alpha: 0.6),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.image_outlined, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Text(
                '参考图（可选）',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const SizedBox(width: 6),
              if (image != null)
                Text(
                  '按图配色 · 不套内置配方',
                  style: TextStyle(fontSize: 10.5, color: c.grass),
                ),
              const Spacer(),
              if (image == null)
                OutlinedButton.icon(
                  key: const Key('skin_ai_ref_pick'),
                  onPressed: _busy || _analyzingRef ? null : _pickReferenceImage,
                  icon: const Icon(Icons.add_photo_alternate_outlined, size: 15),
                  label: const Text('选图'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                    minimumSize: const Size(0, 30),
                    textStyle: const TextStyle(fontSize: 11.5),
                  ),
                )
              else ...[
                TextButton(
                  key: const Key('skin_ai_ref_reanalyze'),
                  onPressed: _busy || _analyzingRef
                      ? null
                      : () => _analyzeReference(force: true),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    minimumSize: const Size(0, 30),
                    textStyle: const TextStyle(fontSize: 11.5),
                  ),
                  child: const Text('重新识别'),
                ),
                IconButton(
                  key: const Key('skin_ai_ref_clear'),
                  onPressed: _busy || _analyzingRef ? null : _clearReference,
                  icon: const Icon(Icons.close, size: 16),
                  tooltip: '移除参考图',
                  visualDensity: VisualDensity.compact,
                  constraints: const BoxConstraints(),
                  padding: const EdgeInsets.all(4),
                ),
              ],
            ],
          ),
          if (image != null && _canonicalHit) ...[
            const SizedBox(height: 8),
            _buildRefModeChoice(c),
          ],
          if (image == null) ...[
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '传角色立绘或剧照，识别分层外观与主色后按图配色。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
              ),
            ),
          ] else ...[
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(
                    color: c.card,
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: c.line2),
                  ),
                  clipBehavior: Clip.antiAlias,
                  // 缩略图只有 72×72，按展示尺寸解码：手机原图十几 MB 按原分辨率
                  // 解码会在每次重绘时吃掉几十 MB 内存并卡住界面。
                  child: Image.memory(
                    image,
                    fit: BoxFit.contain,
                    cacheWidth: 216,
                    filterQuality: FilterQuality.medium,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _refName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11, color: c.text),
                      ),
                      const SizedBox(height: 4),
                      if (_analyzingRef)
                        Row(
                          children: [
                            SizedBox(
                              width: 10,
                              height: 10,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: c.grass,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              '视觉模型正在看图…',
                              style: TextStyle(fontSize: 11, color: c.grass),
                            ),
                          ],
                        )
                      else if (analysis != null)
                        Text(
                          '识别为：${analysis.subject.trim().isEmpty ? '未命名角色' : analysis.subject}'
                          '${analysis.tags.isEmpty ? '' : ' · ${analysis.tags.take(4).join(' / ')}'}',
                          style: TextStyle(fontSize: 11, color: c.text2, height: 1.4),
                        )
                      else
                        Text(
                          '尚未识别（识别失败不影响点生成，届时会用文字描述）',
                          style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
                        ),
                      if (analysis != null && analysis.isPartialFrame) ...[
                        const SizedBox(height: 4),
                        Text(
                          '这张图只看到头部/上半身：下半身（裤子、靴子）配色由模型补全，'
                          '可能与原角色不符。',
                          style: TextStyle(fontSize: 10.5, color: c.gold, height: 1.4),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
            if (analysis != null && analysis.colors.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  for (final entry in analysis.colors.entries)
                    _refSwatch(
                      c,
                      SkinReferenceAnalysis.zoneLabels[entry.key] ?? entry.key,
                      entry.value,
                    ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  /// 输入的角色名是否有内置标准配方 —— 有才需要「用内置 / 按图重设计」这个选择。
  bool get _canonicalHit => canonicalRecipeFor(_promptCtrl.text.trim()) != null;

  /// 二选一：按参考图重设计 / 用内置标准配方。
  ///
  /// 为什么必须给这个选择：内置配方是手工调过的（配色、外层档位、明暗都按
  /// 配额校准过），稳定但"不像照片"；按图重设计贴图但会继承照片的瑕疵。
  /// 这两个诉求是冲突的，只能让用户当场选，不能替他猜。
  Widget _buildRefModeChoice(McColors c) {
    final name = _promptCtrl.text.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '「$name」有内置标准配方，选一种走法：',
          style: TextStyle(fontSize: 11, color: c.text2, height: 1.4),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            ChoiceChip(
              key: const Key('skin_ai_ref_mode_design'),
              label: const Text('按参考图重设计'),
              selected: !_refUsePreset,
              onSelected: _busy
                  ? null
                  : (_) => _refreshUi(() => _refUsePreset = false),
            ),
            ChoiceChip(
              key: const Key('skin_ai_ref_mode_preset'),
              label: const Text('用内置标准配方'),
              selected: _refUsePreset,
              onSelected:
                  _busy ? null : (_) => _refreshUi(() => _refUsePreset = true),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          _refUsePreset
              ? '将直接使用内置配方，不看这张图、也不调视觉模型（最省、最稳）；'
                  '图和内置造型的差异会被忽略。'
              : '看这张图取配色与款式，输出会贴图但不与内置造型一致；'
                  '会多一次视觉模型调用。',
          style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
        ),
        if (!_refUsePreset) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  '把内置配色当作全量软先验',
                  style: TextStyle(fontSize: 11.5, color: c.text2),
                ),
              ),
              Switch(
                key: const Key('skin_ai_ref_full_prior'),
                value: _refFullPrior,
                onChanged: _busy
                    ? null
                    : (v) => _refreshUi(() => _refFullPrior = v),
              ),
            ],
          ),
          Text(
            '图上看清的颜色仍优先；只在图上看不清或被遮挡的部位向内置标准配色靠拢（默认关）。',
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
          ),
        ],
      ],
    );
  }

  /// 参考图识别到的一个分区色：小色块 + 中文字段名 + hex。
  Widget _refSwatch(McColors c, String label, String hex) {
    final color = _parseHexColor(hex) ?? c.muted;
    return Container(
      padding: const EdgeInsets.fromLTRB(4, 3, 7, 3),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: c.line2),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(2),
              border: Border.all(color: c.line),
            ),
          ),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 10.5, color: c.text2)),
          const SizedBox(width: 4),
          Text(
            hex.toLowerCase(),
            style: TextStyle(
              fontSize: 10,
              color: c.muted,
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
  }

  /// `#RRGGBB` / `RRGGBB` / `#AARRGGBB` → Color；认不出来返回 null。
  Color? _parseHexColor(String hex) {
    var s = hex.trim().replaceAll('#', '');
    if (s.length == 6) s = 'FF$s';
    if (s.length != 8) return null;
    final v = int.tryParse(s, radix: 16);
    return v == null ? null : Color(v);
  }
}
