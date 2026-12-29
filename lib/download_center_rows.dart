part of 'download_center_panel.dart';

extension _DownloadCenterRows on _DownloadCenterPanelState {
  Widget _resultsCard(McColors c, {required Widget child}) {
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      clipBehavior: Clip.antiAlias,
      child: child,
    );
  }

  Widget _resultsHeader(McColors c) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
      child: Row(
        children: [
          Text(
            _listTitle,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const Spacer(),
          Text(
            'Modrinth · CurseForge · MC百科',
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
        ],
      ),
    );
  }

  Widget _resultsBody(McColors c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      // 结果区轻微淡入上移：搜索出新结果时有明确的「刷新了」反馈。
      // Tween 动画不依赖窗口焦点，未激活也不会卡成空白。
      child: TweenAnimationBuilder<double>(
        key: ValueKey('results_${_results.length}_${_results.first.id}'),
        tween: Tween<double>(begin: 0, end: 1),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
        builder: (context, t, child) => Opacity(
          opacity: 0.5 + 0.5 * t,
          child: Transform.translate(
            offset: Offset(0, 6 * (1 - t)),
            child: child,
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final item in _results) _resultRow(c, item),
            // 热门榜分页：PCL 的下载页也是「加载更多」而不是一次拉完。
            if (_hasMore) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.center,
                child: TextButton.icon(
                  onPressed: _loadingMore || _busy
                      ? null
                      : () => _browse(append: true),
                  icon: _loadingMore
                      ? const SizedBox(
                          width: 13,
                          height: 13,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.expand_more, size: 15),
                  label: Text(
                    _loadingMore ? '加载中…' : '加载更多',
                    style: const TextStyle(fontSize: 11.5),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 4),
          ],
        ),
      ),
    );
  }

  /// 窄屏（< 920）使用的自然高度结果卡片，整块交给外层结果区滚动。
  Widget _resultsPanel(McColors c) {
    return _resultsCard(
      c,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _resultsHeader(c),
          Divider(height: 1, color: c.line2),
          _resultsBody(c),
        ],
      ),
    );
  }

  Widget _detailPlaceholder(McColors c) {
    return Container(
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.touch_app_outlined, size: 30, color: c.muted),
            const SizedBox(height: 10),
            Text('选择左侧资源查看详情', style: TextStyle(fontSize: 12, color: c.muted)),
          ],
        ),
      ),
    );
  }

  Widget _tagPill(McColors c, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: c.grassSoft,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 10.5,
          fontWeight: FontWeight.w600,
          color: c.grassDeep,
        ),
      ),
    );
  }

  Widget _detailPane(McColors c, CenterItem item, {required bool scrollable}) {
    final support = item.gameVersions.take(3).join(' / ');
    final tags = <String>[
      ...item.gameCategories.take(3),
      ...item.loaders.map(
        (l) => l.isEmpty ? '' : l[0].toUpperCase() + l.substring(1),
      ),
    ].where((t) => t.isNotEmpty).toList();
    final summary = item.description.trim();
    final metaParts = <String>[
      if (item.author.trim().isNotEmpty) item.author.trim(),
      if (support.isNotEmpty) '支持 $support',
    ];
    final content = Padding(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: c.card2,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: c.line2),
                ),
                clipBehavior: Clip.antiAlias,
                child: item.iconUrl != null
                    ? Image.network(
                        item.iconUrl!,
                        fit: BoxFit.cover,
                        errorBuilder: (_, _, _) => Center(
                          child: Icon(
                            _kindIcon(_kind),
                            size: 24,
                            color: c.diamond,
                          ),
                        ),
                      )
                    : Center(
                        child: Icon(
                          _kindIcon(_kind),
                          size: 24,
                          color: c.diamond,
                        ),
                      ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w800,
                        color: c.text,
                        height: 1.2,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 5),
                    Text(
                      metaParts.isEmpty
                          ? item.platformLabel
                          : metaParts.join(' · '),
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (tags.isNotEmpty || item.platformLabel.isNotEmpty) ...[
            const SizedBox(height: 12),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final t in tags) _tagPill(c, t),
                McPill(
                  item.platformLabel,
                  tone: item.platform == 'curseforge' ? McTone.warn : McTone.ok,
                ),
              ],
            ),
          ],
          if (summary.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              summary,
              style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.55),
              maxLines: 5,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          const SizedBox(height: 12),
          Divider(height: 1, color: c.line2),
          const SizedBox(height: 10),
          _expandedPanel(c, item),
        ],
      ),
    );
    return Container(
      constraints: const BoxConstraints(minHeight: 420),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      clipBehavior: Clip.antiAlias,
      child: scrollable
          ? WheelScrollView(
              axis: Axis.vertical,
              controller: _detailScroll,
              scrollKey: const ValueKey('download_detail_scroll'),
              child: content,
            )
          : content,
    );
  }

  Widget _resultRow(McColors c, CenterItem item) {
    final key = _itemKey(item);
    final sel =
        _selected?.id == item.id && _selected?.platform == item.platform;
    final expanded = sel && _expandedKey == key;
    final showAction = sel || _hoveredKey == key;
    final displayName = (item.zhName != null && item.zhName!.isNotEmpty)
        ? item.zhName!
        : item.title;
    final hasZh = item.zhName != null && item.zhName!.isNotEmpty;
    return MouseRegion(
      onEnter: (_) {
        if (_hoveredKey != key) _refreshUi(() => _hoveredKey = key);
      },
      onExit: (_) {
        if (_hoveredKey == key) _refreshUi(() => _hoveredKey = null);
      },
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: sel ? c.grassSoft.withValues(alpha: 0.55) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border(
            left: BorderSide(
              color: sel ? c.grass : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        // 背景交给 Material 承担，ListTile 的点击水波纹才不会被 DecoratedBox 盖住。
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            dense: true,
            contentPadding: const EdgeInsets.fromLTRB(8, 5, 4, 5),
            leading: Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.line2),
              ),
              clipBehavior: Clip.antiAlias,
              child: item.iconUrl != null
                  ? Image.network(
                      item.iconUrl!,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => Center(
                        child: Icon(
                          _kindIcon(_kind),
                          size: 20,
                          color: c.diamond,
                        ),
                      ),
                    )
                  : Center(
                      child: Icon(_kindIcon(_kind), size: 20, color: c.diamond),
                    ),
            ),
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        displayName,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: c.text,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (item.platform == 'mcmod') ...[
                      const SizedBox(width: 6),
                      McPill(item.platformLabel, tone: McTone.ok),
                    ],
                    if (item.author.trim().isNotEmpty) ...[
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          item.author.trim(),
                          style: TextStyle(fontSize: 10.5, color: c.muted),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ],
                ),
                // 中文命中时中文做主标题，英文名退到第二行小字；
                // 没有中文时保持原样（MC百科条目标题本身就是中文）。
                if (hasZh)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '原名：${item.title}',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                // 关键信息行：MC版本 / 加载器 / 下载量 / 关注数。
                // 来自搜索 API，零额外请求；用户不必展开就能判断兼容性。
                if (metaLine(item).isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      metaLine(item),
                      style: TextStyle(
                        fontSize: 10,
                        color: c.grassDeep,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
            // 按钮始终可见：不依赖 hover（Windows 桌面鼠标已停在行上时
            // onEnter 不会重新触发，导致按钮"消失"看起来像失效）。
            // MC百科是网页资料站（无直下版本列表），按钮明确标「网页」，
            // 避免用户误点「下载」后发现没有版本信息、以为下载功能坏了。
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (item.downloads > 0)
                  Padding(
                    padding: const EdgeInsets.only(right: 2),
                    child: Text(
                      '月下载 ${formatCount(item.downloads)}',
                      style: TextStyle(fontSize: 10, color: c.muted),
                    ),
                  ),
                // 购物车勾选：MC百科是网页资料站，没有可直下版本，不提供勾选。
                if (item.platform != 'mcmod')
                  Tooltip(
                    message: _cart.containsKey(key) ? '移出购物车' : '加入购物车',
                    child: Checkbox(
                      value: _cart.containsKey(key),
                      onChanged: _busy ? null : (_) => _toggleCart(item),
                      activeColor: c.grass,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                TextButton.icon(
                  onPressed: _busy ? null : () => _toggleExpand(item),
                  style: TextButton.styleFrom(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    item.platform == 'mcmod'
                        ? (expanded
                              ? Icons.expand_less
                              : Icons.travel_explore_outlined)
                        : (expanded ? Icons.expand_less : Icons.download),
                    size: 15,
                    color: c.grassDeep,
                  ),
                  label: Text(
                    item.platform == 'mcmod' ? '网页' : '下载',
                    style: TextStyle(
                      fontSize: 11,
                      color: showAction ? c.grassDeep : c.text2,
                    ),
                  ),
                ),
              ],
            ),
            onTap: _busy ? null : () => _toggleExpand(item),
          ),
        ),
      ),
    );
  }
}
