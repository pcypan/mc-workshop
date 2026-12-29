part of 'glossary_tab.dart';

extension _GlossaryList on _GlossaryTabState {
  Future<void> _loadInitialHeavy() async {
    final cfg = widget.cfg;
    final user = cfg.glossary;
    final ignore = Set<String>.of(cfg.glossaryIgnore);
    final useBuiltin = cfg.useBuiltinGlossary;
    final sort = _sort;
    final typeFilter = _typeFilter;
    final hideDup = _hideDup;
    try {
      final view = await runCpuTask(
        () => _computeGlossaryViewData(
          user: user,
          ignore: ignore,
          useBuiltin: useBuiltin,
          source: 'user',
          sort: sort,
          typeFilter: typeFilter,
          hideDup: hideDup,
          query: '',
          regex: false,
        ),
      );
      if (!mounted) return;
      _refreshUi(() {
        _stats = view.stats;
        _effectiveCount = view.effectiveCount;
        _sortedCacheKey = 'user|${sort.name}|$typeFilter|$hideDup';
        _sortedCache = view.sorted;
        _rows = [
          for (final r in view.rows)
            _GlossaryRow(r.en, r.zh, r.source, r.enHit, r.zhHit, r.type),
        ];
        _initializing = false;
      });
      _rebuildLetterIndex();
    } catch (_) {
      // 后台计算失败时退回同步路径，保证页面仍可用。
      if (!mounted) return;
      _refreshUi(() {
        _stats = analyzeGlossary(widget.cfg.glossary);
        _effectiveCount = _countEffective();
        _rows = _buildRows();
        _initializing = false;
      });
      _rebuildLetterIndex();
    }
  }
  /// 滚动期间关闭行内 Tooltip，停滚约 200ms 后恢复。
  /// 用 ValueNotifier 而不是 setState，避免每帧滚动都重建整页。
  bool _onScrollNotification(ScrollNotification n) {
    _updateActiveLetter(n.metrics.pixels);
    if (n is ScrollStartNotification ||
        n is ScrollUpdateNotification ||
        n is OverscrollNotification) {
      if (!_scrolling.value) _scrolling.value = true;
      _scheduleScrollIdle();
    } else if (n is ScrollEndNotification) {
      _scheduleScrollIdle(short: true);
    }
    return false; // 不拦截，继续冒泡给 Scrollbar
  }

  void _scheduleScrollIdle({bool short = false}) {
    _scrollIdleTimer?.cancel();
    _scrollIdleTimer = Timer(Duration(milliseconds: short ? 200 : 320), () {
      if (mounted) _scrolling.value = false;
    });
  }
  // ------------------------------------------------ 检索与列表

  /// 状态栏的生效词条数：不构造十万级合并 Map，只算数字。
  int _countEffective() => widget.cfg.useBuiltinGlossary
      ? effectiveGlossaryCount(
          widget.cfg.glossary,
          ignore: widget.cfg.glossaryIgnore,
        )
      : widget.cfg.glossary.length;

  /// 词库文件本身按英文序落盘（saveGlossary 与 enAsc 比较器一致），
  /// 默认视图往往已经有序；先做一次 O(n) 检查，有序就跳过 O(n log n) 排序。
  bool _sortedAlready(List<_SortedEntry> rows) {
    for (var i = 1; i < rows.length; i++) {
      final a = rows[i - 1];
      final b = rows[i];
      if (compareTerms(a.en, a.zh, b.en, b.zh, _sort) > 0) return false;
    }
    return true;
  }

  /// 排序后的基底条目（不含搜索结果、选中态等易变信息）。
  /// 词库编辑/忽略集变化时由 [_invalidateSortedCache] 清空；其余切换
  /// （视图/排序/类型/去重）通过 key 自动失效。
  List<_SortedEntry> _sortedEntries() {
    final key = '$_source|${_sort.name}|$_typeFilter|$_hideDup';
    final cached = _sortedCache;
    if (cached != null && _sortedCacheKey == key) return cached;

    final user = widget.cfg.glossary;
    final ignore = widget.cfg.glossaryIgnore;
    final entries = <_SortedEntry>[];
    if (_source != 'builtin') {
      for (final e in user.entries) {
        if (_hideDup && builtinGlossary.containsKey(e.key)) continue;
        entries.add(_SortedEntry(e.key, e.value, 'user'));
      }
    }
    if (_source != 'user') {
      for (final e in builtinGlossary.entries) {
        final overridden = user.containsKey(e.key);
        if (_hideDup && overridden) continue;
        final ignored = ignore.contains(e.key);
        entries.add(
          _SortedEntry(
            e.key,
            e.value,
            overridden
                ? '内置(已覆盖)'
                : ignored
                ? '内置(已忽略)'
                : '内置',
          ),
        );
      }
    }
    // 「全部」视图先用户词后内置词拼接，必然不有序，不做 O(n) 检查；
    // 单源视图本来就按英文序落盘，enAsc 时可以整段跳过排序。
    if (entries.length > 1 && (_source == 'all' || !_sortedAlready(entries))) {
      entries.sort((a, b) => compareTerms(a.en, a.zh, b.en, b.zh, _sort));
    }
    _sortedCacheKey = key;
    _sortedCache = entries;
    return entries;
  }

  void _invalidateSortedCache() {
    _sortedCacheKey = null;
    _sortedCache = null;
  }

  /// 词条首字母分组：A–Z，数字/符号/中文统一归到 '#'。
  String _letterOf(String en) {
    final s = en.trimLeft();
    if (s.isEmpty) return '#';
    final c = s.codeUnitAt(0);
    if (c >= 0x41 && c <= 0x5A) return String.fromCharCode(c);
    if (c >= 0x61 && c <= 0x7A) return String.fromCharCode(c - 32);
    return '#';
  }

  /// 每次列表重建后刷新索引。按 offset 升序排列，索引栏顺序与列表一致
  /// （英文升序时 #→A→Z，降序时 Z→A→#），滚动高亮也按同一顺序查找。
  void _rebuildLetterIndex() {
    final offsets = <String, int>{};
    if (_sort == GlossarySort.enAsc || _sort == GlossarySort.enDesc) {
      for (var i = 0; i < _rows.length; i++) {
        offsets.putIfAbsent(_letterOf(_rows[i].en), () => i);
      }
    }
    _letterOffsets = offsets;
    final order = offsets.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    _letterJumpOrder = List<String>.unmodifiable(order.map((e) => e.key));
    _updateActiveLetter(_scrollCtrl.hasClients ? _scrollCtrl.offset : 0);
  }

  void _updateActiveLetter(double pixels) {
    if (_letterJumpOrder.isEmpty) return;
    final idx = (pixels / _GlossaryTabState._rowHeight).floor();
    String? cur;
    for (final letter in _letterJumpOrder) {
      final off = _letterOffsets[letter];
      if (off == null || off > idx) break;
      cur = letter;
    }
    if (cur != null && cur != _activeLetter.value) _activeLetter.value = cur;
  }

  void _jumpToLetter(String letter) {
    final idx = _letterOffsets[letter];
    if (idx == null || !_scrollCtrl.hasClients) return;
    final max = _scrollCtrl.position.maxScrollExtent;
    final target = (idx * _GlossaryTabState._rowHeight).clamp(0.0, max < 0 ? 0.0 : max);
    _scrollCtrl.animateTo(
      target.toDouble(),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOut,
    );
    _activeLetter.value = letter;
  }

  List<_GlossaryRow> _buildRows() {
    final q = _searchCtl.text.trim();
    final regex = _regex && q.isNotEmpty;
    RegExp? pat;
    if (regex) {
      try {
        pat = RegExp(q, caseSensitive: false);
      } catch (_) {
        return [];
      }
    }
    final ql = q.toLowerCase();
    bool hit(String text) {
      if (q.isEmpty) return false;
      if (pat != null) return pat.hasMatch(text);
      return text.toLowerCase().contains(ql);
    }

    bool visible(String en, String zh) => q.isEmpty || hit(en) || hit(zh);

    bool typeOk(String en) => switch (_typeFilter) {
      'word' => termTypeOf(en) == GlossaryTermType.word,
      'phrase' => termTypeOf(en) == GlossaryTermType.phrase,
      _ => true,
    };

    // 基底已经按当前排序排好，搜索/类型筛选只需顺序过滤，不再重排命中集。
    // 显示排序只影响列表，词库落盘顺序仍由 saveGlossary 固定，保证 diff 稳定。
    final rows = <_GlossaryRow>[];
    for (final e in _sortedEntries()) {
      if (!typeOk(e.en) || !visible(e.en, e.zh)) continue;
      rows.add(
        _GlossaryRow(
          e.en,
          e.zh,
          e.source,
          hit(e.en),
          hit(e.zh),
          termTypeOf(e.en),
        ),
      );
    }
    return rows;
  }

  /// 空态「清空筛选」：恢复数据源/类型/搜索三项，让被筛掉的术语重新可见。
  void _resetFilters() {
    _searchCtl.clear();
    _searchTimer?.cancel();
    _refreshUi(() {
      _source = 'all';
      _typeFilter = 'all';
    });
    widget.cfg.glossaryTypeFilter = 'all';
    widget.cfg.saveConfig();
    _refresh();
  }

  /// [statsChanged] 只在词库键集合真的变化时传 true。
  /// 搜索 / 排序 / 切筛选都复用缓存统计（实测全量统计 43.7ms）。
  void _refresh({bool statsChanged = false}) {
    final seq = ++_refreshSeq;
    final selectedEn = {
      for (final r in _rows)
        if (r.selected) r.en,
    };
    final heavy = widget.cfg.glossary.length >= _kHeavyGlossaryThreshold;
    final needStats = statsChanged || _statsDirty;
    if (heavy && (needStats || _sortedCache == null)) {
      // 大词库的统计与排序对「我的 / 内置 / 全部」都放后台：
      // 全部视图合并后可达几十万条，同步排序同样会冻结主线程。
      // 先标记待重算并清空排序缓存，后台结果被更新请求打断时下一次刷新会接力。
      _statsDirty = true;
      _invalidateSortedCache();
      unawaited(_refreshHeavy(seq, selectedEn));
      return;
    }
    if (needStats) {
      _stats = analyzeGlossary(widget.cfg.glossary);
      _statsDirty = false;
      _invalidateSortedCache();
    }
    _effectiveCount = _countEffective();
    _rows = _buildRows();
    _rebuildLetterIndex();
    for (final r in _rows) {
      if (selectedEn.contains(r.en)) r.selected = true;
    }
    if (_searchCtl.text.trim().isEmpty) {
      _matchInfo = '';
    } else if (_regex && !_regexValid()) {
      _matchInfo = '正则无效';
    } else {
      _matchInfo = '命中 ${_rows.length} 条';
    }
    _refreshUi(() {});
  }

  /// 大词库编辑后的重计算：统计/生效条数/重排/筛选放后台 isolate，
  /// 回来后一次落位。序号过期说明期间又有新刷新，直接丢弃；由于入口处
  /// 已把 [_statsDirty] 置 true 并清空排序缓存，新刷新会重新派发后台重算。
  Future<void> _refreshHeavy(int seq, Set<String> selectedEn) async {
    final cfg = widget.cfg;
    final user = cfg.glossary;
    final ignore = Set<String>.of(cfg.glossaryIgnore);
    final useBuiltin = cfg.useBuiltinGlossary;
    final source = _source;
    final sort = _sort;
    final typeFilter = _typeFilter;
    final hideDup = _hideDup;
    final query = _searchCtl.text;
    final regex = _regex;
    _GlossaryViewData view;
    try {
      view = await runCpuTask(
        () => _computeGlossaryViewData(
          user: user,
          ignore: ignore,
          useBuiltin: useBuiltin,
          source: source,
          sort: sort,
          typeFilter: typeFilter,
          hideDup: hideDup,
          query: query,
          regex: regex,
        ),
      );
    } catch (_) {
      if (!mounted || seq != _refreshSeq) return;
      _stats = analyzeGlossary(widget.cfg.glossary);
      _statsDirty = false;
      _invalidateSortedCache();
      _effectiveCount = _countEffective();
      _rows = _buildRows();
      _rebuildLetterIndex();
      _refreshUi(() {});
      return;
    }
    if (!mounted || seq != _refreshSeq) return;
    _stats = view.stats;
    _statsDirty = false;
    _effectiveCount = view.effectiveCount;
    _invalidateSortedCache();
    if (!view.regexInvalid) {
      _sortedCacheKey = '$source|${sort.name}|$typeFilter|$hideDup';
      _sortedCache = view.sorted;
    }
    final q = query.trim();
    _rows = [
      for (final r in view.rows)
        _GlossaryRow(r.en, r.zh, r.source, r.enHit, r.zhHit, r.type)
          ..selected = selectedEn.contains(r.en),
    ];
    if (q.isEmpty) {
      _matchInfo = '';
    } else if (view.regexInvalid) {
      _matchInfo = '正则无效';
    } else {
      _matchInfo = '命中 ${_rows.length} 条';
    }
    _rebuildLetterIndex();
    _refreshUi(() {});
  }
}
