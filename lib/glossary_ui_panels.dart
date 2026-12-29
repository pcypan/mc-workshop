part of 'glossary_tab.dart';

extension _GlossaryUiPanels on _GlossaryTabState {
  /// 效果图 23 右栏：当前词库构成与质量/快照摘要（只读汇总，不改业务入口）。
  Widget _buildSummarySide(McColors c) {
    final counts = glossarySourceCounts(
      widget.cfg.glossary,
      ignore: widget.cfg.glossaryIgnore,
    );
    final total = counts.effective > 0 ? counts.effective : 1;
    Widget bar(String label, int value, Color color) {
      final ratio = (value / total).clamp(0.0, 1.0);
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    style: TextStyle(fontSize: 11, color: c.text2),
                  ),
                ),
                Text(
                  '$value',
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: ratio,
                minHeight: 4,
                backgroundColor: c.line2,
                color: color,
              ),
            ),
          ],
        ),
      );
    }

    Widget infoRow(String title, String note) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
            ),
          ),
          Text(note, style: TextStyle(fontSize: 10.5, color: c.muted)),
        ],
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.fromLTRB(14, 13, 14, 14),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '当前词库',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: c.text2,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '$_effectiveCount',
                key: const Key('glossary_side_effective'),
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: c.text,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                '合并去重后的有效内置词条',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
              const SizedBox(height: 12),
              bar('我的词库', counts.user, c.grass),
              bar('CFPA 标准', counts.cfpaBuiltin, c.diamond),
              bar(
                '基础与其他内置',
                counts.baseBuiltin +
                    counts.mc1710Builtin +
                    counts.i18ndictBuiltin +
                    counts.deltaBuiltin,
                c.gold,
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: c.card,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.line2),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '质量与快照',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: c.text2,
                ),
              ),
              infoRow('词库审计', '${_stats.duplicateGroups} 组待处理'),
              Divider(height: 1, color: c.line2),
              infoRow('自动修复', '预览后应用'),
              Divider(height: 1, color: c.line2),
              infoRow('滚动快照', '最近 10 份'),
              Divider(height: 1, color: c.line2),
              infoRow('词库试译', '输入短语测试'),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: c.grassSoft.withValues(alpha: 0.4),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '批量操作：翻译、替换与忽略可在左侧列表和下方操作区完成。',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: c.text2,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildStatusBar() {
    final counts = glossarySourceCounts(
      widget.cfg.glossary,
      ignore: widget.cfg.glossaryIgnore,
    );
    return Row(
      children: [
        Expanded(
          child: Text(
            '词库：生效 $_effectiveCount 条（基础 ${counts.baseBuiltin} + '
            'CFPA ${counts.cfpaBuiltin} + 1.7.10 ${counts.mc1710Builtin} + '
            'i18n ${counts.i18ndictBuiltin} + 增量 ${counts.deltaBuiltin} + '
            '我的 ${counts.user}）'
            '${counts.ignored > 0 ? ' · 已忽略 ${counts.ignored} 条' : ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            '我的词库：单词 ${_stats.words} · 短语 ${_stats.phrases}'
            '${_stats.duplicateGroups > 0 ? ' · 相同词条 ${_stats.duplicateGroups} 组' : ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              color: _stats.duplicateGroups > 0
                  ? Colors.deepOrange
                  : McColors.of(context).muted,
            ),
          ),
        ),
        IconButton(
          key: const Key('glossary_source_info'),
          tooltip: '查看词库来源与合规声明',
          icon: const Icon(Icons.info_outline, size: 17),
          visualDensity: VisualDensity.compact,
          onPressed: () async {
            await showDialog<void>(
              context: context,
              builder: (_) => AlertDialog(
                title: const Text('词库来源与合规'),
                content: SizedBox(width: 520, child: _buildSourcePanel()),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  /// 来源、优先级与合规一屏可见：条数走共享计数函数，不复制 CFPA 词库。
  Widget _buildSourcePanel() {
    final counts = glossarySourceCounts(
      widget.cfg.glossary,
      ignore: widget.cfg.glossaryIgnore,
    );
    final c = McColors.of(context);
    return McPanel(
      key: const Key('glossary_source_panel'),
      title: '词库来源与合规',
      note: '基础 → CFPA → 1.7.10 → i18n → 增量 → 我的（优先级递增）',
      icon: Icons.info_outline,
      padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
      child: Wrap(
        spacing: 10,
        runSpacing: 3,
        children: [
          McT('基础内置 ${counts.baseBuiltin} 条'),
          McT('CFPA 内置 ${counts.cfpaBuiltin} 条'),
          McT('1.7.10 补全 ${counts.mc1710Builtin} 条'),
          McT('i18n 补全 ${counts.i18ndictBuiltin} 条'),
          McT('增量补丁 ${counts.deltaBuiltin} 条'),
          McT('合并去重 ${counts.mergedBuiltin} 条'),
          McT('我的词库 ${counts.user} 条', bold: true),
          McT('已忽略 ${counts.ignored} 条'),
          McT('生效 ${counts.effective} 条', bold: true),
          Tooltip(
            message: kCommunityCredits,
            waitDuration: const Duration(milliseconds: 300),
            child: Text(
              'CC BY-NC-SA 4.0 · 免费非商业 · 署名 / 相同方式共享',
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar() {
    // 防止 config.json 里存了未知值导致 DropdownButton 断言失败
    final fuzzyMode =
        const ['all', 'phrase', 'word'].contains(widget.cfg.fuzzyTermMode)
        ? widget.cfg.fuzzyTermMode
        : 'all';
    return Column(
      children: [
        Row(
          children: [
            const Text('词库：', style: TextStyle(fontSize: 13)),
            for (final (v, label) in [
              ('user', '我的词库'),
              ('builtin', '内置词库'),
              ('all', '全部'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(label),
                  selected: _source == v,
                  onSelected: (_) {
                    _refreshUi(() => _source = v);
                    _refresh();
                  },
                ),
              ),
            const Spacer(),
            if (_undoStack.isNotEmpty)
              TextButton.icon(
                onPressed: _undo,
                icon: const Icon(Icons.undo, size: 18),
                label: Text('撤销(${_undoStack.length})'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchCtl,
                decoration: const InputDecoration(
                  labelText: '搜索术语…',
                  prefixIcon: Icon(Icons.search),
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) {
                  _searchTimer?.cancel();
                  _searchTimer = Timer(const Duration(milliseconds: 200), () {
                    if (mounted) _refresh();
                  });
                },
              ),
            ),
            const SizedBox(width: 8),
            FilterChip(
              label: const Text('正则'),
              selected: _regex,
              onSelected: (v) {
                _refreshUi(() => _regex = v);
                _refresh();
              },
            ),
            const SizedBox(width: 8),
            FilterChip(
              label: const Text('🚫 隐藏重复'),
              selected: _hideDup,
              onSelected: (v) {
                _refreshUi(() => _hideDup = v);
                _refresh();
              },
            ),
            const SizedBox(width: 8),
            Tooltip(
              message:
                  '只影响列表显示：列表行固定单行高度，过长时按窗口宽度首尾保留、'
                  '中间用省略号；关闭后显示全文开头，超出部分在行尾省略。\n'
                  '词库内容与词库文件不做任何改动。'
                  '搜索时只显示命中附近的片段；悬停看全文，右键或复制按钮可复制完整原文。',
              child: FilterChip(
                label: const Text('紧凑显示'),
                selected: _compactDisplay,
                onSelected: (v) => _refreshUi(() => _compactDisplay = v),
              ),
            ),
            const SizedBox(width: 8),
            if (_matchInfo.isNotEmpty)
              Text(
                _matchInfo,
                style: TextStyle(
                  fontSize: 12,
                  color: McColors.of(context).muted,
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 2,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('类型：', style: TextStyle(fontSize: 13)),
            for (final (v, label) in [
              ('all', '全部'),
              ('word', '单词'),
              ('phrase', '短语'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: ChoiceChip(
                  label: Text(label, style: const TextStyle(fontSize: 12)),
                  selected: _typeFilter == v,
                  visualDensity: VisualDensity.compact,
                  onSelected: (_) {
                    _refreshUi(() => _typeFilter = v);
                    widget.cfg.glossaryTypeFilter = v;
                    widget.cfg.saveConfig();
                    _refresh();
                  },
                ),
              ),
            const Text('排序：', style: TextStyle(fontSize: 13)),
            SizedBox(
              width: 150,
              child: DropdownButton<GlossarySort>(
                isExpanded: true,
                isDense: true,
                value: _sort,
                underline: const SizedBox.shrink(),
                items: [
                  for (final s in GlossarySort.values)
                    DropdownMenuItem(
                      value: s,
                      child: Text(
                        glossarySortLabel(s),
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  _refreshUi(() => _sort = v);
                  widget.cfg.glossarySort = v.name;
                  widget.cfg.saveConfig();
                  _refresh();
                },
              ),
            ),
            const Tooltip(
              message: '控制哪些类型的词条参与「模糊子短语替换」；精确匹配始终不受影响',
              child: Text('模糊匹配：', style: TextStyle(fontSize: 13)),
            ),
            SizedBox(
              width: 96,
              child: DropdownButton<String>(
                isExpanded: true,
                isDense: true,
                value: fuzzyMode,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(
                    value: 'all',
                    child: Text('全部', style: TextStyle(fontSize: 12)),
                  ),
                  DropdownMenuItem(
                    value: 'phrase',
                    child: Text('仅短语', style: TextStyle(fontSize: 12)),
                  ),
                  DropdownMenuItem(
                    value: 'word',
                    child: Text('仅单词', style: TextStyle(fontSize: 12)),
                  ),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  _refreshUi(() => widget.cfg.fuzzyTermMode = v);
                  widget.cfg.saveConfig();
                  final label = switch (v) {
                    'phrase' => '仅短语',
                    'word' => '仅单词',
                    _ => '全部',
                  };
                  widget.onLog('模糊替换范围已设为「$label」。');
                },
              ),
            ),
            OutlinedButton.icon(
              onPressed: _showAudit,
              icon: const Icon(Icons.health_and_safety_outlined, size: 18),
              label: const Text('词库自检'),
            ),
          ],
        ),
      ],
    );
  }
}
