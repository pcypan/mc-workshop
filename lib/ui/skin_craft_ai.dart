part of 'skin_craft_page.dart';

extension _SkinCraftAi on _SkinCraftPageState {
  Widget _advancedSubLabel(McColors c, String text) => Text(
        text,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: c.text2,
        ),
      );

  Widget _aiPanel(
    McColors c, {
    Key? key,
    required IconData icon,
    required String title,
    String? subtitle,
    required Widget child,
  }) {
    return Container(
      key: key,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: c.grass),
              const SizedBox(width: 7),
              Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 10),
          child,
        ],
      ),
    );
  }

  Widget _compactSwitch(
    McColors c, {
    required Key key,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Switch(key: key, value: value, onChanged: onChanged),
        ],
      ),
    );
  }

  Widget _buildAiAdvanced(McColors c) {
    return Material(
      color: c.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: c.line2),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: const Key('skin_ai_advanced'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          dense: true,
          leading: Icon(Icons.tune_rounded, size: 16, color: c.grass),
          title: Text(
            '高级选项',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: c.text,
            ),
          ),
          subtitle: Text(
            '出图复查、自动回炉、同族变体',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
          children: [
            _compactSwitch(
              c,
              key: const Key('skin_ai_look_review'),
              title: '出图后用视觉模型复查',
              subtitle: '检查脸型、背面和立体感；会多一次视觉调用',
              value: widget.cfg.skinLookReview,
              onChanged: _busy
                  ? null
                  : (v) {
                      widget.cfg.skinLookReview = v;
                      widget.cfg.saveConfig();
                      _refreshUi(() {});
                    },
            ),
            Divider(height: 1, color: c.line2),
            _compactSwitch(
              c,
              key: const Key('skin_ai_repair_round'),
              title: '不合格自动回炉一次',
              subtitle: '带着问题清单重生成一次；结果更好才替换',
              value: widget.cfg.skinRepairRound,
              onChanged: _busy
                  ? null
                  : (v) {
                      widget.cfg.skinRepairRound = v;
                      widget.cfg.saveConfig();
                      _refreshUi(() {});
                    },
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  key: const Key('skin_ai_family'),
                  onPressed: (_busy || _history.isEmpty) ? null : _spawnFamily,
                  icon: const Icon(Icons.groups_outlined, size: 16),
                  label: const Text('同族变体 ×3'),
                ),
                OutlinedButton.icon(
                  key: const Key('skin_ai_import'),
                  onPressed:
                      (_busy || _skinPng == null) ? null : _importCurrentSkin,
                  icon: const Icon(Icons.settings_backup_restore, size: 16),
                  label: const Text('反推配方'),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _history.isEmpty
                  ? '先出一张，再按它的造型换色'
                  : '换色不花钱；反推会把当前图还原成可编辑配方',
              style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAiSkillTile(McColors c) {
    return Material(
      color: c.card,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: c.line2),
      ),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: const Key('skin_ai_skill'),
          tilePadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
          dense: true,
          leading: Icon(Icons.auto_awesome_outlined, size: 16, color: c.grass),
          title: Text(
            '内置技能 · ${SkinGenSkill.name} ${SkinGenSkill.version}',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: c.text,
            ),
          ),
          subtitle: Text(
            '生成时自动调用：先定配色与零件，再按 UV 逐像素绘制',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
          children: [
            for (final section in SkinGenSkill.methodology) ...[
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 2),
                child: Text(
                  section.title,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: c.grass,
                  ),
                ),
              ),
              for (final point in section.points)
                Padding(
                  padding: const EdgeInsets.only(left: 8, top: 2),
                  child: Text(
                    '· $point',
                    style: TextStyle(
                      fontSize: 11,
                      color: c.muted,
                      height: 1.4,
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildAiSource(McColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _aiPanel(
          c,
          key: const Key('skin_ai_panel_prompt'),
          icon: Icons.edit_outlined,
          title: '角色描述',
          subtitle: '写一句角色名或外观描述，也可附一张参考图',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const Key('skin_ai_prompt'),
                controller: _promptCtrl,
                maxLines: 3,
                onChanged: (_) => _refreshUi(() {}),
                decoration: const InputDecoration(
                  hintText: '例如：迪迦奥特曼、孙悟空、红发女骑士',
                  helperText: '写清角色名、主色和标志性细节即可',
                  helperMaxLines: 1,
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  SizedBox(
                    width: 18,
                    height: 18,
                    child: Checkbox(
                      key: const Key('skin_ai_auto_expand'),
                      value: _autoExpand,
                      onChanged: _busy || _refImage != null
                          ? null
                          : (v) => _refreshUi(() => _autoExpand = v ?? true),
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _refImage != null
                          ? '已有参考图，跳过自动扩写'
                          : '短描述自动扩写为完整角色设定',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.muted,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              _buildReferenceCard(c),
              if (_expandedPrompt.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  key: const Key('skin_ai_expanded'),
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: c.card,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.grass.withValues(alpha: 0.5)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(Icons.auto_awesome, size: 14, color: c.grass),
                          const SizedBox(width: 6),
                          Text(
                            'AI 扩写的角色形象（可直接修改后再生成）',
                            style: TextStyle(fontSize: 11, color: c.grass),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _expandedPrompt,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: c.text,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          key: const Key('skin_ai_use_expanded'),
                          onPressed: _busy
                              ? null
                              : () => _refreshUi(
                                    () => _promptCtrl.text = _expandedPrompt,
                                  ),
                          icon: const Icon(Icons.edit_outlined, size: 14),
                          label: const Text('填入提示词框微调'),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 12),
        _aiPanel(
          c,
          key: const Key('skin_ai_panel_options'),
          icon: Icons.tune_outlined,
          title: '生成设置',
          subtitle: '选择体型和一次生成的数量',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (ctx, box) {
                  final gender = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _advancedSubLabel(c, '角色性别'),
                      const SizedBox(height: 8),
                      _genderSelector(c),
                    ],
                  );
                  final batch = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _advancedSubLabel(c, '一次出几张'),
                      const SizedBox(height: 8),
                      _batchCountSelector(c),
                    ],
                  );
                  if (box.maxWidth >= 460) {
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: gender),
                        const SizedBox(width: 18),
                        Expanded(child: batch),
                      ],
                    );
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      gender,
                      const SizedBox(height: 14),
                      batch,
                    ],
                  );
                },
              ),
              const SizedBox(height: 12),
              _buildAiAdvanced(c),
            ],
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          key: const Key('skin_ai_generate'),
          onPressed: _busy ? null : _generateAi,
          icon: Icon(
            _refImage != null ? Icons.image_search : Icons.auto_awesome,
            size: 18,
          ),
          label: Text(_busy
              ? '正在生成皮肤…'
              : _refImage != null && _refUsePreset && _canonicalHit
                  ? '用内置标准配方生成'
                  : _refImage != null
                      ? (_refBatchCount > 1
                          ? '按参考图生成 $_refBatchCount 张候选'
                          : '按参考图生成皮肤')
                      : (_batchCount > 1
                          ? '生成 $_batchCount 张候选皮肤'
                          : '生成皮肤')),
          style: FilledButton.styleFrom(
            minimumSize: const Size(double.infinity, 46),
          ),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('skin_ai_regenerate'),
          onPressed: _busy || _lastPrompt.isEmpty ? null : _regenerate,
          icon: const Icon(Icons.refresh, size: 16),
          label: Text(_lastWasReference
              ? '换一批（复用参考图描述）'
              : '换一批（复用提示词）'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(double.infinity, 40),
          ),
        ),
        const SizedBox(height: 12),
        _buildDirectCard(c),
        const SizedBox(height: 12),
        _buildAiSkillTile(c),
        if (_genStage.isNotEmpty) _buildProgress(c),
        if (_aiImage != null || _skinPng != null) ...[
          const SizedBox(height: 20),
          _sectionLabel(c, Icons.visibility_outlined, '生成预览'),
          const SizedBox(height: 10),
          if (_history.isNotEmpty) _buildHistory(c),
          _buildPreview(c),
          if (_aiImage != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                '已按「皮肤制作」方式贴成完整皮肤：正面、背面、展开图都在下方预览。',
                style: TextStyle(fontSize: 12, color: c.grass, height: 1.5),
              ),
            ),
        ],
        const SizedBox(height: 12),
        _buildApiSettings(c),
      ],
    );
  }

  /// 「AI 直绘」分支：和上面那个联网生成按钮并列的第二条路。
  ///
  /// 刻意做成一张有边框的卡而不是一个复选框：这两条路线产物形态一样、
  /// 价格差两个数量级（这边 0 token），必须让人一眼看出是两回事。
  Widget _buildDirectCard(McColors c) {
    final entry = directSkinFor(_promptCtrl.text);
    final hasName = _promptCtrl.text.trim().isNotEmpty;
    final enabled = !_busy && !_directBusy && hasName;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.brush_outlined, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Text(
                'AI 直绘',
                style: TextStyle(
                    fontSize: 12, fontWeight: FontWeight.w600, color: c.text),
              ),
              const SizedBox(width: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: c.grass.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  '本机 · 0 token',
                  style: TextStyle(fontSize: 10, color: c.grass),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            entry != null
                ? '已认出「${entry.display}」，可直接出 ${entry.palettes.length} 张同造型配色候选。'
                : '定稿角色 0 token 出图：${kDirectSkins.map((e) => e.display).join('、')}；'
                    '其他名字让模型写规格后本机绘制。',
            style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final e in kDirectSkins)
                InkWell(
                  key: Key('skin_direct_pick_${e.id}'),
                  onTap: _busy || _directBusy
                      ? null
                      : () => _refreshUi(() => _promptCtrl.text = e.display),
                  borderRadius: BorderRadius.circular(4),
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                    decoration: BoxDecoration(
                      color: entry?.id == e.id
                          ? c.grass.withValues(alpha: 0.18)
                          : c.card,
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: entry?.id == e.id ? c.grass : c.line2,
                      ),
                    ),
                    child: Text(
                      e.display,
                      style: TextStyle(
                        fontSize: 11,
                        color: entry?.id == e.id ? c.grass : c.text,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('skin_direct_generate'),
            onPressed: enabled ? _generateDirect : null,
            icon: Icon(
              _directBusy ? Icons.hourglass_empty : Icons.auto_fix_high,
              size: 16,
            ),
            label: Text(_directBusy
                ? '正在出图…'
                : !hasName
                    ? '先输一个角色名'
                    : entry != null
                        ? '直绘出 ${entry.palettes.length} 张候选（0 token）'
                        : '让模型写规格，直绘 3 张'),
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(double.infinity, 38),
            ),
          ),
          if (_directCards.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(
              '点一张选用（只换配色，不改造型）',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
            const SizedBox(height: 8),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (var i = 0; i < _directCards.length; i++) ...[
                  if (i > 0) const SizedBox(width: 8),
                  Expanded(
                    child: InkWell(
                      key: Key('skin_direct_card_$i'),
                      onTap: () => _selectDirect(i),
                      borderRadius: BorderRadius.circular(8),
                      child: Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          color: c.card,
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: _directIndex == i ? c.grass : c.line2,
                            width: _directIndex == i ? 1.6 : 1,
                          ),
                        ),
                        child: Column(
                          children: [
                            SkinFigure(
                              bytes: _directCards[i].png,
                              cacheKey:
                                  'direct_${_directCards[i].title}_$i',
                              model: _gender == CharacterGender.female
                                  ? SkinModel.slim
                                  : SkinModel.classic,
                              showOuter: true,
                              width: 64,
                              height: 128,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              _directCards[i].paletteLabel,
                              style: TextStyle(
                                fontSize: 10.5,
                                color: _directIndex == i ? c.grass : c.muted,
                              ),
                              textAlign: TextAlign.center,
                            ),
                            if (_directCards[i].capePng != null)
                              Text(
                                '含披风',
                                style:
                                    TextStyle(fontSize: 9.5, color: c.muted),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _genderSelector(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final g in CharacterGender.values)
                ChoiceChip(
                  key: Key('skin_craft_gender_${g.wire}'),
                  label: Text(
                    '${g.label}性 · ${g == CharacterGender.female ? 'Alex' : 'Steve'}',
                  ),
                  selected: _gender == g,
                  onSelected: _busy
                      ? null
                      : (_) => _refreshUi(() {
                            _gender = g;
                            _status = '';
                          }),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '男 = classic（宽肩）· 女 = slim（细臂）',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
        ],
      );

  /// 一次生成出几张候选：扩写只做一次，配方并发 N 次，结果全进历史任挑。
  /// 上限 3——再多会瞬间吃掉 N 倍额度、且容易撞供应商限流。
  Widget _batchCountSelector(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            children: [
              for (final n in const [1, 2, 3])
                ChoiceChip(
                  key: Key('skin_ai_batch_$n'),
                  label: Text('$n 张'),
                  selected: _batchCount == n,
                  onSelected: _busy
                      ? null
                      : (_) => _refreshUi(() => _batchCount = n),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            _batchCount == 1
                ? '只出 1 张，最省额度。'
                : _refImage != null && _refCapBatch && _batchCount > 2
                    ? '默认最多 2 张，可在下方关闭上限。'
                    : '并发出 $_batchCount 张候选，扩写只扣一次费，生成后任挑。',
            style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
          ),
          if (_refImage != null && _batchCount > 2) ...[
            const SizedBox(height: 2),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '参考图模式最多出 2 张',
                    style: TextStyle(fontSize: 11.5, color: c.text2),
                  ),
                ),
                Switch(
                  key: const Key('skin_ai_ref_cap_batch'),
                  value: _refCapBatch,
                  onChanged: _busy
                      ? null
                      : (v) => _refreshUi(() => _refCapBatch = v),
                ),
              ],
            ),
          ],
        ],
      );

  Widget _buildProgress(McColors c) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(
              key: const Key('skin_ai_progress'),
              value: _genProgress.clamp(0.0, 1.0),
              minHeight: 6,
            ),
            const SizedBox(height: 6),
            Text(
              '${(_genProgress * 100).round()}% · $_genStage',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ),
      );
}
