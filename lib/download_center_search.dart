part of 'download_center_panel.dart';

extension _DownloadCenterSearch on _DownloadCenterPanelState {
  /// 切换分类/新结果出来后把结果区滚回顶部，避免沿用上一批结果的滚动位置。
  void _resetResultsScroll() {
    if (!_resultsScroll.hasClients) return;
    _resultsScroll.jumpTo(0);
  }

  /// 切换选中的资源时右侧详情回到顶部，避免沿用上一条的滚动位置。
  void _resetDetailScroll() {
    if (!_detailScroll.hasClients) return;
    _detailScroll.jumpTo(0);
  }

  /// 实际参与搜索的版本：用户手动选的优先，否则跟随当前实例。
  String get _effectiveVersion =>
      (_version == null || _version!.isEmpty) ? widget.gameVersion : _version!;

  /// 实际参与搜索的加载器：用户手动选的优先，否则跟随当前实例；
  /// 资源包/光影/整合包默认不带加载器（这些类别本身不按加载器分发）。
  String get _effectiveLoader {
    if (_loader != null) return _loader!; // 用户显式选了（含空串=不筛选）
    return _kind == CenterKind.mod ? widget.loader : '';
  }

  /// 当前分类对应的标准资源子目录名。
  String get _subFolder => switch (_kind) {
    CenterKind.mod => AppConfig.modFolder,
    CenterKind.resourcepack => AppConfig.resourcePackFolder,
    CenterKind.shader => AppConfig.shaderFolder,
    CenterKind.datapack => AppConfig.dataPackFolder,
    CenterKind.modpack => AppConfig.modFolder,
  };

  /// 整合包下载目录：面板内指定 > 设置页/默认安装路径 > 游戏目录（无配置兜底）。
  String get _effectiveModpackDir {
    final custom = _modpackDownloadDir.trim();
    if (custom.isNotEmpty) return custom;
    final root = widget.cfg?.modpackDownloadRoot() ?? '';
    if (root.isNotEmpty) return root;
    return widget.mcDir;
  }

  /// 非整合包资源的下载目标目录（两套逻辑只在这里分流）。
  ///
  /// 游戏中心：mod / 资源包 / 光影 / 数据包一律落到该实例对应文件夹，
  /// 完全不读 gameCenterDownloadDir（老配置常被误填成 downloads）。
  /// 其他入口：按系统设置的资源下载目录保存。
  String get _effectiveTargetDir {
    final cfg = widget.cfg;
    final scopeIsGame = widget.downloadScope == 'game';
    if (scopeIsGame) {
      return gameInstanceResourceDir(
        mcDir: widget.mcDir,
        instanceDir: widget.gameInstanceDir,
        isolated: widget.gameInstanceIsolated,
        subFolder: _subFolder,
        modsDir: widget.modsDir,
      );
    }
    final custom = (cfg?.resourceDownloadDir ?? '').trim();
    if (custom.isNotEmpty) {
      return '$custom${Platform.pathSeparator}$_subFolder';
    }
    final root = cfg?.resourceDownloadRoot() ?? '';
    if (root.isEmpty) {
      // 无配置（测试/独立入口）时保留旧行为，避免目标目录为空。
      return widget.mcDir.isEmpty
          ? ''
          : '$widget.mcDir${Platform.pathSeparator}$_subFolder';
    }
    return '$root${Platform.pathSeparator}$_subFolder';
  }

  /// 目标目录为空时的场景化提示。
  String get _emptyTargetHint => widget.downloadScope == 'game'
      ? '请先在游戏设置里指定游戏目录'
      : '请先在设置页「下载与默认路径」里指定资源下载目录';

  void _resetFilterValues() {
    _category = '';
    _version = null;
    _loader = null;
    _sort = CenterSort.relevance;
  }

  /// 筛选条件变更：立即应用新值；已有关键词时立即重搜，避免"改了筛选却没反应"。
  /// 筛选是明确操作，不跟输入防抖，保持即时反馈。
  void _onFilterChanged(void Function() apply) {
    _searchDebounce?.cancel();
    _refreshUi(apply);
    _persistViewPrefs();
    if (_busy) return;
    // 没有关键词时改筛选也要立刻反映到列表（热门榜同样按类别/版本/排序过滤）。
    if (_query.text.trim().isNotEmpty) {
      _search();
    } else {
      _browse();
    }
  }

  /// 视图偏好写入配置：调用方传了 cfg 才持久化，测试/无配置场景零影响。
  void _persistViewPrefs() {
    final prefs = widget.cfg;
    if (prefs == null) return;
    prefs
      ..centerKind = _kind.name
      ..centerPlatform = _platform.name
      ..centerCategory = _category
      ..centerVersion = _version ?? ''
      ..centerLoader = _loader ?? ''
      ..centerSort = _sort.name
      // 输入框里仍是默认目录时存空串，保持「留空 = 跟随安装目录」。
      ..modpackDownloadDir =
          AppConfig.samePath(
            _modpackDownloadDir.trim(),
            AppConfig.modpackDownloadDefault(),
          )
          ? ''
          : _modpackDownloadDir;
    prefs.saveConfig();
  }

  /// 输入框每次变化：取消上一次调度，停顿 450ms 后再搜。
  /// 空关键词不调度（避免清空输入时弹「先输入关键词」）。
  /// 忙时不打断当前搜索，但记下"有新输入"——当前搜索结束后会自动补搜最新词，
  /// 绝不让用户边搜边打的内容被吞掉。
  void _onQueryChanged(String value) {
    _searchDebounce?.cancel();
    if (value.trim().isEmpty) {
      // 清空关键字 = 回到热门榜（搜索框空了还留着旧结果会让人以为卡住）。
      if (_busy) return;
      _searchDebounce = Timer(_DownloadCenterPanelState._searchDebounceDelay, () {
        if (mounted && !_busy) _browse();
      });
      return;
    }
    if (_busy) {
      _queryChangedWhileBusy = true;
      return;
    }
    _searchDebounce = Timer(_DownloadCenterPanelState._searchDebounceDelay, () {
      if (!mounted || _busy) {
        if (mounted && _busy) _queryChangedWhileBusy = true;
        return;
      }
      _search();
    });
  }

  /// 立即搜索（回车 / 点搜索按钮）：取消待执行的防抖，避免连搜两次。
  /// 忙时不并发发起（会与进行中的搜索竞争 seq），改为标记结束后补搜最新词。
  void _searchNow() {
    _searchDebounce?.cancel();
    if (_busy) {
      _queryChangedWhileBusy = true;
      return;
    }
    _search();
  }

  Future<void> _search() async {
    final seq = ++_searchSeq;
    _queryChangedWhileBusy = false;
    final q = _query.text.trim();
    if (q.isEmpty) {
      widget.onWarn('先输入要搜索的关键词');
      return;
    }
    _currentBrowseCacheKey = null;
    _refreshUi(() {
      _busy = true;
      _browsing = false;
      _hasMore = false;
      _status = '搜索 $q…';
      _results = const [];
      _selected = null;
      _files = const [];
      _picked = null;
      _expandedKey = null;
      _hoveredKey = null;
    });
    try {
      late final List<CenterItem> r;
      // 繁体输入先归一为简体（PCL 同样处理），让 MC百科与海外平台都能命中。
      final normalizedQuery = toSimplifiedChinese(q);
      var searchQuery = normalizedQuery;
      var zhNote = '';
      if (_platform == CenterPlatform.mcmod) {
        // MC百科只支持关键词检索；类别/版本/加载器/排序筛选对它不生效。
        r = await searchMcmod(normalizedQuery, kind: _kind, limit: 30);
      } else {
        List<CenterItem> zhItems = const [];
        if (needsChineseResolution(q)) {
          // 中文检索：先用 MC百科把中文名解析成英文资源名，再搜海外平台。
          final resolved = await resolveChineseQuery(
            normalizedQuery,
            kind: _kind,
            limit: 8,
            store: _zhStore,
            cacheStore: _onlineStore,
          );
          zhItems = resolved.items;
          if (resolved.english.isNotEmpty) searchQuery = resolved.english;
          zhNote = resolved.notice.isNotEmpty
              ? '⚠ ${resolved.notice}'
              : resolved.fromLocal
              ? '本地译名库「$q」→ 英文关键词「${resolved.english}」'
              : resolved.english.isEmpty
              ? (zhItems.isEmpty
                    ? '中文检索「$q」解析失败，已用原词搜索'
                    : '中文检索「$q」未找到对应英文名，已列出 MC百科结果')
              : '中文检索「$q」→ 英文关键词「${resolved.english}」';
        }
        final base = await searchCenter(
          searchQuery,
          kind: _kind,
          gameVersion: _effectiveVersion,
          loader: _effectiveLoader,
          platform: _platform,
          category: _category,
          sort: _sort,
        );
        // 可直下结果（Modrinth/CurseForge）永远排前面，MC百科网页资料沉到末尾。
        // 之前把 MC百科结果排首位，用户点开只有网页面板看不到版本列表，
        // 误以为「下载 bug 没修好」——排序修正后第一条就是能展开版本的结果。
        r = assembleSearchResults(
          base,
          _platform == CenterPlatform.both ? zhItems : const <CenterItem>[],
          _platform,
        );
      }
      if (!mounted) return;
      _refreshUi(() {
        _results = r;
        _status = r.isEmpty
            ? '没有找到匹配结果，换个关键词或平台试试'
            : _platform == CenterPlatform.mcmod
            ? '找到 ${r.length} 个 MC百科中文结果（点行尾网页查看）'
            : zhNote.isEmpty
            ? '找到 ${r.length} 个结果'
            : '$zhNote · 找到 ${r.length} 个结果';
      });
      // 异步补中文名对照，不阻塞结果展示。
      _enrichZhNames(r, seq);
    } catch (e) {
      if (!mounted) return;
      // 解析失效与「无结果」区分开：给出可操作的切换来源提示，
      // 而不是让用户对着空白列表猜发生了什么。
      final msg = e is DataSourceParseException ? e.uiMessage : '搜索失败：$e';
      _refreshUi(() => _status = msg);
      widget.onWarn(msg);
    } finally {
      if (mounted) {
        _refreshUi(() => _busy = false);
        // 搜索期间用户又输入了新词：立刻安排补搜（短防抖避免高频抖动），
        // 保证"边搜边打"的最终关键词一定会翻到结果。
        if (_queryChangedWhileBusy && _query.text.trim().isNotEmpty) {
          _queryChangedWhileBusy = false;
          _searchDebounce?.cancel();
          _searchDebounce = Timer(_DownloadCenterPanelState._searchDebounceDelay, () {
            if (mounted && !_busy && _query.text.trim().isNotEmpty) {
              _search();
            }
          });
        }
      }
    }
  }

  /// 热门榜缓存 key：同一分类/筛选条件下共享上次结果。
  String _browseCacheKey() {
    final f = widget.browseFetcher;
    return [
      f == null ? 'default' : 'fetcher:${identityHashCode(f)}',
      _kind.name,
      _platform.name,
      _browseSort.name,
      _category,
      _effectiveVersion,
      _effectiveLoader,
    ].join('\u0001');
  }

  void _trimBrowseCache() {
    while (_browseCache.length > _browseCacheMaxEntries) {
      _browseCache.remove(_browseCache.keys.first);
    }
  }

  /// 拉取「热门」列表（空关键词浏览）。[append] 为 true 时追加下一页。
  ///
  /// PCL 的资源下载页打开即列出热门资源，不必先输关键词再搜；本方法就是
  /// 这一行为：空 query + 按下载量排序 + 分页。筛选条件（类别 / 版本 /
  /// 加载器 / 排序）照常生效，切分类时优先复用内存缓存，缓存过期或手动
  /// 刷新才重新请求。
  Future<void> _browse({bool append = false, bool force = false}) async {
    // MC百科只有关键词检索，没有热门榜。
    if (_platform == CenterPlatform.mcmod) {
      if (append || _busy) return;
      _currentBrowseCacheKey = null;
      _refreshUi(() {
        _browsing = false;
        _results = const [];
        _hasMore = false;
        _browsePage = 0;
        _status = '';
      });
      return;
    }
    final cacheKey = _browseCacheKey();
    if (!append && !force) {
      final cached = _browseCache[cacheKey];
      if (cached != null && cached.isFresh(_browseCacheTtl)) {
        ++_searchSeq;
        _queryChangedWhileBusy = false;
        _currentBrowseCacheKey = cacheKey;
        _refreshUi(() {
          _busy = false;
          _loadingMore = false;
          _browsing = true;
          _browseTried = true;
          _browsePage = cached.page;
          _hasMore = cached.hasMore;
          _results = List<CenterItem>.of(cached.items);
          _selected = null;
          _files = const [];
          _picked = null;
          _expandedKey = null;
          _hoveredKey = null;
          _status = cached.status;
        });
        _resetResultsScroll();
        return;
      }
    }
    final seq = ++_searchSeq;
    final nextPage = append ? _browsePage + 1 : 1;
    if (append) {
      _refreshUi(() => _loadingMore = true);
    } else {
      _queryChangedWhileBusy = false;
      _currentBrowseCacheKey = cacheKey;
      _refreshUi(() {
        _busy = true;
        _loadingMore = false;
        _browsing = true;
        _browseTried = true;
        _browsePage = 0;
        _hasMore = false;
        _status = '正在加载热门$_kindLabel…';
        _results = const [];
        _selected = null;
        _files = const [];
        _picked = null;
        _expandedKey = null;
        _hoveredKey = null;
      });
    }
    try {
      final r = await _fetchBrowse(nextPage);
      if (!mounted || seq != _searchSeq) return;
      final nextResults = append ? [..._results, ...r] : r;
      final nextHasMore = r.length >= _DownloadCenterPanelState._browseLimit;
      final nextStatus = r.isEmpty
          ? (append ? '没有更多了' : '暂时没取到热门$_kindLabel，可直接搜索关键词，或点下方「重试」')
          : '';
      _currentBrowseCacheKey = cacheKey;
      _refreshUi(() {
        _browsePage = nextPage;
        _hasMore = nextHasMore;
        _results = nextResults;
        _status = nextStatus;
      });
      if (!append) _resetResultsScroll();
      // 成功结果（包括追加页）写回内存缓存，切换分类再回来时直接展示。
      _browseCache[cacheKey] = _BrowseCacheEntry(
        items: List<CenterItem>.of(nextResults),
        page: nextPage,
        hasMore: nextHasMore,
        status: nextStatus,
        savedAt: DateTime.now(),
      );
      _trimBrowseCache();
      if (r.isNotEmpty) _enrichZhNames(_results, seq, cacheKey: cacheKey);
    } catch (e) {
      if (!mounted || seq != _searchSeq) return;
      final msg = e is DataSourceParseException
          ? e.uiMessage
          : '加载热门$_kindLabel失败：$e';
      _refreshUi(() {
        _browsing = !append;
        _status = msg;
      });
      if (!append) widget.onWarn(msg);
    } finally {
      if (mounted && seq == _searchSeq) {
        _refreshUi(() {
          _busy = false;
          _loadingMore = false;
        });
      }
    }
  }

  /// 浏览数据源：生产走 [searchCenter]（空关键词），测试可注入。
  Future<List<CenterItem>> _fetchBrowse(int page) {
    final f = widget.browseFetcher;
    if (f != null) {
      return f(
        query: '',
        kind: _kind,
        platform: _platform,
        sort: _browseSort,
        category: _category,
        gameVersion: _effectiveVersion,
        loader: _effectiveLoader,
        page: page,
        limit: _DownloadCenterPanelState._browseLimit,
      );
    }
    return searchCenter(
      '',
      kind: _kind,
      gameVersion: _effectiveVersion,
      loader: _effectiveLoader,
      platform: _platform,
      category: _category,
      sort: _browseSort,
      limit: _DownloadCenterPanelState._browseLimit,
      page: page,
    );
  }

  /// 用 MC百科中文检索给英文资源名补中文对照；失败/过期搜索静默跳过。
  Future<void> _enrichZhNames(
    List<CenterItem> items,
    int seq, {
    String? cacheKey,
  }) async {
    if (items.isEmpty || _platform == CenterPlatform.mcmod) return;
    final names = await lookupMcmodZhNames(
      items,
      store: _zhStore,
      cacheStore: _onlineStore,
    );
    if (names.isEmpty) return;
    final resolved = items.map((it) {
      final zh = names['${it.platform}:${it.id}'];
      return zh == null ? it : it.copyWith(zhName: zh);
    }).toList();
    // 先把中文名回写缓存，即使页面已切走，切回来也能直接看到中文名。
    final key = cacheKey ?? (_browsing ? _currentBrowseCacheKey : null);
    final entry = key == null ? null : _browseCache[key];
    if (entry != null) entry.items = List<CenterItem>.of(resolved);
    if (!mounted || seq != _searchSeq) return;
    _refreshUi(() {
      _results = resolved;
    });
  }

}
