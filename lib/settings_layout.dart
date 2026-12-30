part of 'settings_tab.dart';

extension _SettingsLayout on _SettingsTabState {
  List<_SettingsEntry> get _filteredSettingsEntries {
    final q = _settingsQuery.trim().toLowerCase();
    if (q.isEmpty) return _settingsEntries;
    return _settingsEntries
        .where((entry) {
          return entry.title.toLowerCase().contains(q) ||
              entry.description.toLowerCase().contains(q) ||
              entry.group.toLowerCase().contains(q) ||
              entry.keywords.any((k) => k.toLowerCase().contains(q));
        })
        .toList(growable: false);
  }

  _SettingsEntry get _currentSettingsEntry =>
      _settingsEntries.firstWhere((e) => e.section == _settingsSection);

  void _onSettingsSearchChanged(String value) {
    final next = value.trim().toLowerCase();
    _refreshUi(() {
      _settingsQuery = value;
      if (next.isEmpty) return;
      final matches = _filteredSettingsEntries;
      if (matches.isNotEmpty &&
          !matches.any((e) => e.section == _settingsSection)) {
        _settingsSection = matches.first.section;
      }
    });
  }

  Widget _settingsSidebar(McColors c) {
    final entries = _filteredSettingsEntries;
    return Container(
      width: 216,
      padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: SizedBox(
              height: 34,
              child: TextField(
                key: const Key('settings_search'),
                controller: _settingsSearchCtl,
                onChanged: _onSettingsSearchChanged,
                style: const TextStyle(fontSize: 12),
                decoration: InputDecoration(
                  hintText: '搜索设置',
                  hintStyle: TextStyle(fontSize: 12, color: c.muted),
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    size: 15,
                    color: c.muted,
                  ),
                  prefixIconConstraints: const BoxConstraints(
                    minWidth: 30,
                    minHeight: 30,
                  ),
                  suffixIcon: _settingsQuery.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清除搜索',
                          icon: const Icon(Icons.close_rounded, size: 14),
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(),
                          onPressed: () {
                            _settingsSearchCtl.clear();
                            _onSettingsSearchChanged('');
                          },
                        ),
                  isDense: true,
                  filled: true,
                  fillColor: c.page,
                  contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.line2),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide(color: c.line2),
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: entries.isEmpty
                ? Padding(
                    padding: const EdgeInsets.all(18),
                    child: Text(
                      '没有匹配的设置分类，换个关键词试试。',
                      style: TextStyle(fontSize: 12, color: c.muted),
                    ),
                  )
                : SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 8, top: 2),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final entry in entries)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Material(
                              color: entry.section == _settingsSection
                                  ? c.grassSoft
                                  : Colors.transparent,
                              borderRadius: BorderRadius.circular(9),
                              child: InkWell(
                                key: Key('settings_nav_${entry.section.name}'),
                                borderRadius: BorderRadius.circular(9),
                                onTap: () => _refreshUi(
                                  () => _settingsSection = entry.section,
                                ),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 11,
                                    vertical: 11,
                                  ),
                                  child: Row(
                                    children: [
                                      Icon(
                                        entry.icon,
                                        size: 17,
                                        color: entry.section == _settingsSection
                                            ? c.grassDeep
                                            : c.muted,
                                      ),
                                      const SizedBox(width: 10),
                                      Expanded(
                                        child: Text(
                                          entry.title,
                                          style: TextStyle(
                                            fontSize: 12.5,
                                            fontWeight:
                                                entry.section ==
                                                    _settingsSection
                                                ? FontWeight.w700
                                                : FontWeight.w500,
                                            color:
                                                entry.section ==
                                                    _settingsSection
                                                ? c.grassDeep
                                                : c.text2,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  /// 从原长列表中仅取出当前分类。锚点本身不渲染，因此不会出现分隔线或
  /// 空白占位；所有字段控制器和回调仍是原来那一份。
  List<Widget> _visibleSettingsChildren(List<Widget> all) {
    final visible = <Widget>[];
    SettingsSection? current;
    for (final child in all) {
      if (child is _SettingsAnchor) {
        current = child.section;
        continue;
      }
      if (current == _settingsSection) visible.add(child);
    }
    return visible;
  }

  Widget _settingsLayout(McColors c, List<Widget> allChildren) {
    final entry = _currentSettingsEntry;
    final visible = _visibleSettingsChildren(allChildren);
    if (widget.embeddedInLocalize) {
      return ColoredBox(
        color: Colors.transparent,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 14, 24, 22),
          child: Container(
            padding: const EdgeInsets.fromLTRB(22, 18, 22, 24),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.line2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  entry.title,
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  entry.description,
                  style: TextStyle(fontSize: 12, color: c.muted),
                ),
                const SizedBox(height: 14),
                ...visible,
              ],
            ),
          ),
        ),
      );
    }
    return ColoredBox(
      color: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 16, 24, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '应用设置',
              style: TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
                color: c.text,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '全局偏好集中在这里。当前实例的 Java、内存与启动参数仍归“实例设置”。',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
            const SizedBox(height: 14),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _settingsSidebar(c),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Container(
                      clipBehavior: Clip.antiAlias,
                      decoration: BoxDecoration(
                        color: c.card,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: c.line2),
                      ),
                      child: Material(
                        color: c.card,
                        child: ListView(
                          key: PageStorageKey<String>(
                            'settings_${entry.section.name}',
                          ),
                          padding: const EdgeInsets.fromLTRB(26, 22, 26, 28),
                          children: [
                            Row(
                              key: Key(
                                'settings_content_${entry.section.name}',
                              ),
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        entry.title,
                                        style: TextStyle(
                                          fontSize: 20,
                                          fontWeight: FontWeight.w800,
                                          color: c.text,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        entry.description,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: c.muted,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            ...visible,
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
