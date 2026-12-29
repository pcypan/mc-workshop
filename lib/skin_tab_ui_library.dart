// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 SkinTabState 的私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'skin_tab.dart';

extension _SkinTabLibraryUi on SkinTabState {
  Widget _libraryPanel(McColors c) {
    final localAll = _lib.entries;
    final local = _filteredEntries;
    final builtin = _filteredBuiltin;
    final showLocal = _sourceFilter == 'local' || _sourceFilter == 'cape';
    final showBuiltin = _sourceFilter == 'builtin' || _sourceFilter == 'cape';
    final localList = _sourceFilter == 'cape'
        ? local.where((e) => SkinTabState.hasCapeBadge(e.capeFileName)).toList()
        : local;
    final builtinList = _sourceFilter == 'cape'
        ? builtin.where((s) => SkinTabState.hasCapeBadge(s.cape)).toList()
        : builtin;
    final count = (showLocal ? localList.length : 0) +
        (showBuiltin ? builtinList.length : 0);
    final selected = _selectedId == null
        ? null
        : localAll.cast<SkinEntry?>().firstWhere(
              (e) => e?.id == _selectedId,
              orElse: () => null,
            );
    final deleteTarget = selected ?? _lib.current;

    Widget grid;
    if (count == 0) {
      grid = Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.person_search_outlined, size: 34, color: c.muted),
            const SizedBox(height: 8),
            Text(
              _query.isEmpty ? '这里还没有皮肤' : '没有找到匹配「$_query」的皮肤',
              style: TextStyle(fontSize: 12.5, color: c.muted),
            ),
            const SizedBox(height: 4),
            Text(
              _query.isEmpty ? '导入 PNG 或从内置原创皮肤里挑一张' : '试试英文名或其他关键词',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ),
      );
    } else {
      final tiles = <Widget>[
        if (showLocal)
          for (final e in localList) _compactLocalTile(e, c),
        if (showBuiltin)
          for (final s in builtinList) _compactBuiltinTile(s, c),
      ];
      grid = GridView.builder(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        itemCount: tiles.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisSpacing: 7,
          crossAxisSpacing: 7,
          childAspectRatio: 0.80,
        ),
        itemBuilder: (_, i) => tiles[i],
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2.withValues(alpha: 0.7)),
        boxShadow: const [
          BoxShadow(
            color: Color(0x0F2B547D),
            blurRadius: 18,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 14, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      '皮肤库',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      _sourceFilter == 'cape' ? '含披风 $count' : '共 $count 款',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: c.muted,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '本地皮肤 ${localAll.length} · 内置原创皮肤 ${_builtin.length} · '
                  '支持 64×32 / 64×64 / 64×128 PNG',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
                const SizedBox(height: 9),
                SizedBox(
                  height: 34,
                  child: TextField(
                    controller: _searchCtrl,
                    onChanged: (v) => setState(() => _query = v),
                    style: TextStyle(fontSize: 12.5, color: c.text),
                    decoration: InputDecoration(
                      hintText: '搜索英文名，如 Amber、Glacier',
                      hintStyle: TextStyle(fontSize: 11.5, color: c.muted),
                      isDense: true,
                      contentPadding: const EdgeInsets.symmetric(vertical: 8),
                      filled: true,
                      fillColor: c.page.withValues(alpha: 0.75),
                      prefixIcon: Icon(Icons.search, size: 17, color: c.muted),
                      prefixIconConstraints:
                          const BoxConstraints(minWidth: 34, minHeight: 32),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: '清空搜索',
                              padding: EdgeInsets.zero,
                              icon: Icon(Icons.close, size: 15, color: c.muted),
                              onPressed: () {
                                _searchCtrl.clear();
                                setState(() => _query = '');
                              },
                            ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide(color: c.line2),
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(9),
                        borderSide: BorderSide(color: c.grass, width: 1.3),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 9),
                Container(
                  height: 34,
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    color: c.page.withValues(alpha: 0.7),
                    borderRadius: BorderRadius.circular(9),
                  ),
                  child: Row(
                    children: [
                      _filterSegment(c, '本地', 'local'),
                      _filterSegment(c, '内置', 'builtin'),
                      _filterSegment(c, '含披风', 'cape'),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(child: grid),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 2),
            child: Wrap(
              spacing: 2,
              runSpacing: 0,
              children: [
                for (final site in kSkinSites)
                  TextButton(
                    key: Key('skin_site_bar_${site.id}'),
                    onPressed: () => openWebUrl(site.url),
                    style: TextButton.styleFrom(
                      minimumSize: const Size(0, 26),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 3),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: c.grassDeep,
                      textStyle: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w500,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.open_in_new, size: 10.5),
                        const SizedBox(width: 3),
                        Text(site.label),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          Container(
            margin: const EdgeInsets.fromLTRB(10, 2, 10, 10),
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 6),
            decoration: BoxDecoration(
              color: c.page.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.line2.withValues(alpha: 0.6)),
            ),
            child: Column(
              children: [
                Row(
                  children: [
                    _panelAction(c, '导入 PNG', _importFile, primary: true),
                    _panelAction(c, '下载皮肤', _showDownloadDialog),
                    _panelAction(c, '批量导入', _showBatchImportDialog),
                  ],
                ),
                Divider(height: 10, thickness: 1, color: c.line2),
                Row(
                  children: [
                    _panelAction(c, '本地目录', _openSkinDir),
                    _panelAction(c, '还原默认', _busy ? null : _uninstall),
                    _panelAction(
                      c,
                      '删除',
                      _busy || deleteTarget == null
                          ? null
                          : () => _delete(deleteTarget),
                      danger: true,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

}
