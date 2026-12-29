part of 'glossary_tab.dart';

extension _GlossaryUiList on _GlossaryTabState {
  Widget _buildListView() {
    if (_rows.isEmpty) {
      final q = _searchCtl.text.trim();
      final filtered = q.isNotEmpty || _typeFilter != 'all' || _source != 'all';
      // 数据源本身是否有词：按当前视图判断，不能用 effectiveCount（含内置，
      // 即使「我的词条」为空也 >0），否则空词库会误报「没有匹配的术语」。
      final sourceEmpty = switch (_source) {
        'user' => widget.cfg.glossary.isEmpty,
        'builtin' => builtinGlossary.isEmpty,
        _ => widget.cfg.glossary.isEmpty && builtinGlossary.isEmpty,
      };
      return Expanded(
        child: McEmpty(
          sourceEmpty ? '词库还没有术语' : '没有匹配的术语',
          icon: Icons.translate_outlined,
          child: filtered && !sourceEmpty
              ? OutlinedButton.icon(
                  onPressed: _resetFilters,
                  icon: const Icon(Icons.filter_alt_off_outlined, size: 16),
                  label: const Text('清空筛选'),
                )
              : null,
        ),
      );
    }
    return Expanded(
      child: Card(
        margin: EdgeInsets.zero,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // 扣掉 leading 图标、行尾徽标/按钮和内边距，得到两行文字的可用宽度。
            var textWidth = constraints.maxWidth - 300;
            if (textWidth < 160) textWidth = 160;
            final q = _searchCtl.text.trim();
            final searching = q.isNotEmpty;
            // 显示串缓存 key：任一影响因素变化时整批失效，行内按需重算。
            final displayKey =
                '$_compactDisplay|$q|$_regex|${textWidth.round()}';

            // 只影响显示：完整模式给全文；紧凑模式下命中行给「命中附近片段」，
            // 其余按窗口宽度首尾保留、中间省略。任何模式都不改词库数据。
            String display(String raw, bool hit) {
              if (!_compactDisplay) return flattenTermForDisplay(raw);
              if (searching && hit) {
                return termSearchSnippet(
                  raw,
                  query: q,
                  regex: _regex,
                  availableWidth: textWidth,
                );
              }
              return elideTermMiddleForWidth(raw, availableWidth: textWidth);
            }

            final scheme = Theme.of(context).colorScheme;
            final highlightStyle = TextStyle(
              backgroundColor: scheme.primaryContainer,
              color: scheme.onPrimaryContainer,
              fontWeight: FontWeight.bold,
            );

            final letterRailVisible = _letterJumpOrder.isNotEmpty;
            return Stack(
              children: [
                Scrollbar(
                  controller: _scrollCtrl,
                  thumbVisibility: true,
                  thickness: 10,
                  radius: const Radius.circular(5),
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _onScrollNotification,
                    child: ValueListenableBuilder<bool>(
                      valueListenable: _scrolling,
                      builder: (context, scrolling, _) => ListView.builder(
                        controller: _scrollCtrl,
                        // 给右侧字母索引留出空间，避免行尾按钮被遮挡。
                        padding: EdgeInsets.only(
                          right: letterRailVisible ? 30 : 0,
                        ),
                        itemCount: _rows.length,
                        itemExtent: _GlossaryTabState._rowHeight,
                        addAutomaticKeepAlives: false,
                        addSemanticIndexes: false,
                        itemBuilder: (context, i) {
                          final r = _rows[i];
                          final t = r.displayFor(displayKey, display);
                          return _GlossaryTile(
                            key: ValueKey<String>('${r.source}|${r.en}'),
                            row: r,
                            enText: t.$1,
                            zhText: t.$2,
                            enPreview: t.$3,
                            zhPreview: t.$4,
                            query: q,
                            regex: _regex,
                            highlightStyle: highlightStyle,
                            showTooltip: !scrolling,
                            ignored: widget.cfg.glossaryIgnore.contains(r.en),
                            onSecondaryTap: (pos) =>
                                _showRowMenu(context, pos, r),
                            onCopy: () => _copyFullEntry(r, 'pair'),
                            onCopyAsUser: () => _copyAsUser(r),
                            onToggleIgnore: () => _toggleIgnore(r),
                            onEdit: () => _editEntry(r),
                            onDelete: () => _deleteEntry(r),
                          );
                        },
                      ),
                    ),
                  ),
                ),
                if (letterRailVisible)
                  _buildLetterRail(context, constraints.maxHeight),
              ],
            );
          },
        ),
      ),
    );
  }

  /// 通讯录式字母索引：贴在列表右侧，点字母跳到该分组首行，滚动时高亮当前组。
  /// [availableHeight] 来自 LayoutBuilder，保证矮窗口下索引栏不会溢出。
  Widget _buildLetterRail(BuildContext context, double availableHeight) {
    if (_letterJumpOrder.isEmpty) return const SizedBox.shrink();
    final c = McColors.of(context);
    const perLetter = 20.0;
    // 极矮窗口下 availableHeight - 16 可能为负；clamp 的 min > max 会抛
    // ArgumentError，这里先夹到 0 再收紧，保证索引栏只会缩成 0 高度。
    final maxRail = availableHeight > 16 ? availableHeight - 16 : 0.0;
    if (maxRail <= 0) return const SizedBox.shrink();
    final railHeight = (_letterJumpOrder.length * perLetter).clamp(
      0.0,
      maxRail,
    );
    return Positioned(
      right: 12,
      top: (availableHeight - railHeight) / 2,
      child: SizedBox(
        height: railHeight,
        child: ValueListenableBuilder<String?>(
          valueListenable: _activeLetter,
          builder: (context, active, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              for (final letter in _letterJumpOrder)
                Expanded(
                  child: InkWell(
                    key: ValueKey<String>('letter_rail_$letter'),
                    onTap: () => _jumpToLetter(letter),
                    borderRadius: BorderRadius.circular(4),
                    child: Center(
                      child: Text(
                        letter,
                        style: TextStyle(
                          fontSize: 10,
                          height: 1,
                          fontWeight: active == letter
                              ? FontWeight.bold
                              : FontWeight.normal,
                          color: active == letter ? c.grass : c.text2,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  bool _regexValid() {
    try {
      RegExp(_searchCtl.text.trim(), caseSensitive: false);
      return true;
    } catch (_) {
      return false;
    }
  }

  Widget _buildMaintenanceBar() {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 窄窗口下自动换行，避免 5 个按钮把这一行撑出横向溢出。
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  onPressed: _add,
                  icon: const Icon(Icons.add),
                  label: const Text('新增'),
                ),
                OutlinedButton.icon(
                  onPressed: _clearUser,
                  icon: const Icon(Icons.delete_sweep_outlined),
                  label: const Text('清空我的词库'),
                ),
                OutlinedButton.icon(
                  onPressed: _import,
                  icon: const Icon(Icons.file_open_outlined),
                  label: const Text('导入 JSON 合并'),
                ),
                Tooltip(
                  message:
                      '软件已内置 CFPA 标准译名；导入更新的资源包可覆盖内置词条。'
                      '词条来自 CFPA 社区项目（CC BY-NC-SA 4.0），鸣谢全体译者',
                  child: OutlinedButton.icon(
                    onPressed: _importCfpa,
                    icon: const Icon(Icons.public),
                    label: const Text('导入 CFPA 资源包'),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _export,
                  icon: const Icon(Icons.save_alt),
                  label: const Text('导出我的词库'),
                ),
                OutlinedButton.icon(
                  onPressed: _loadGlossaryFile,
                  icon: const Icon(Icons.folder_open),
                  label: const Text('词库文件…'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _enCtl,
                    decoration: const InputDecoration(
                      labelText: '英文术语',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _zhCtl,
                    decoration: const InputDecoration(
                      labelText: '中文翻译',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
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
                OutlinedButton.icon(
                  onPressed: _translating
                      ? null
                      : () => _startTranslate([
                          for (final r in _selectedRows()) r.en,
                        ], '翻译选中'),
                  icon: const Icon(Icons.translate),
                  label: const Text('翻译选中'),
                ),
                OutlinedButton.icon(
                  onPressed: _translating
                      ? null
                      : () => _startTranslate([
                          for (final r in _visibleRows()) r.en,
                        ], '翻译全部可见'),
                  icon: const Icon(Icons.translate),
                  label: const Text('翻译全部可见'),
                ),
                OutlinedButton.icon(
                  onPressed: _replaceDialog,
                  icon: const Icon(Icons.find_replace),
                  label: const Text('🔁 替换译词'),
                ),
                SizedBox(
                  width: 160,
                  child: TextField(
                    controller: _quickCtl,
                    decoration: const InputDecoration(
                      labelText: '快速翻译',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (v) {
                      _quickTranslate(v);
                      _quickCtl.clear();
                    },
                  ),
                ),
                OutlinedButton(
                  onPressed: _translating
                      ? null
                      : () {
                          _quickTranslate(_quickCtl.text);
                          _quickCtl.clear();
                        },
                  child: const Text('翻译并加入'),
                ),
              ],
            ),
            const Divider(height: 24),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 260,
                  child: TextField(
                    key: const Key('glossary_trial_input'),
                    controller: _trialCtl,
                    decoration: const InputDecoration(
                      labelText: '词库试译（仅本地，不联网）',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _glossaryTrial(),
                  ),
                ),
                FilledButton.tonalIcon(
                  key: const Key('glossary_trial_button'),
                  onPressed: _glossaryTrial,
                  icon: const Icon(Icons.manage_search),
                  label: const Text('试译'),
                ),
                OutlinedButton.icon(
                  key: const Key('glossary_trial_add_button'),
                  onPressed:
                      (_trialZh != null &&
                          _trialZh!.isNotEmpty &&
                          _trialKind != 'asis')
                      ? _trialAddToUser
                      : null,
                  icon: const Icon(Icons.add),
                  label: const Text('加入我的词库'),
                ),
              ],
            ),
            if (_trialKind.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  key: const Key('glossary_trial_result'),
                  _trialResultLabel(),
                  style: TextStyle(
                    fontSize: 12,
                    color: _trialKind == 'miss'
                        ? Colors.grey
                        : Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
            const SizedBox(height: 4),
            Text(
              '提示：内置词库（${builtinGlossary.length} 条）只读且自动套用；'
              '「复制为我的词条」可覆盖内置译名，「忽略」可让某条内置词不再套用。'
              '列表默认紧凑显示（只隐藏显示、不改词库）；悬停看全文，右键或复制按钮可复制完整原文。',
              style: TextStyle(fontSize: 12, color: McColors.of(context).muted),
            ),
          ],
        ),
      ),
    );
  }
}
