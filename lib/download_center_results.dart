part of 'download_center_panel.dart';

extension _DownloadCenterResults on _DownloadCenterPanelState {
  Widget _kindTab(
    McColors c,
    String label,
    IconData icon,
    bool selected,
    VoidCallback? onTap,
  ) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? c.card : Colors.transparent,
          borderRadius: BorderRadius.circular(9),
          border: selected ? Border.all(color: c.line2) : null,
          boxShadow: selected
              ? [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.05),
                    blurRadius: 6,
                    offset: const Offset(0, 1),
                  ),
                ]
              : null,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 15, color: selected ? c.grassDeep : c.text2),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? c.grassDeep : c.text2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _resultArea(McColors c) {
    if (_busy && _results.isEmpty) {
      return _statusScroll(c, _loadingPanel(c));
    }
    if (_results.isEmpty) {
      return _statusScroll(c, _emptyPanel(c));
    }
    final selected = _selected;
    final open = selected != null && _expandedKey == _itemKey(selected);
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 920;
        if (!wide) {
          return WheelScrollView(
            axis: Axis.vertical,
            controller: _resultsScroll,
            scrollKey: const ValueKey('download_results_scroll_narrow'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _resultsPanel(c),
                if (open) ...[
                  const SizedBox(height: 12),
                  _detailPane(c, selected, scrollable: false),
                ],
                _footerPanels(c),
              ],
            ),
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              flex: 3,
              child: _resultsCard(
                c,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _resultsHeader(c),
                    Divider(height: 1, color: c.line2),
                    // 仅左侧结果区接管滚轮；页头和右侧详情不跟着移动。
                    Expanded(
                      child: WheelScrollView(
                        axis: Axis.vertical,
                        controller: _resultsScroll,
                        scrollKey: const ValueKey('download_results_scroll'),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [_resultsBody(c), _footerPanels(c)],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              flex: 2,
              child: open
                  ? _detailPane(c, selected, scrollable: true)
                  : _detailPlaceholder(c),
            ),
          ],
        );
      },
    );
  }

  /// 无结果/加载/空态整页滚动容器：仍限制在结果区内，不带动外层页头。
  Widget _statusScroll(McColors c, Widget panel) {
    return WheelScrollView(
      axis: Axis.vertical,
      controller: _resultsScroll,
      scrollKey: const ValueKey('download_status_scroll'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [panel, _footerPanels(c)],
      ),
    );
  }

  Widget _loadingPanel(McColors c) {
    final msg = _status.isNotEmpty
        ? _status
        : (_browsing ? '正在加载热门$_kindLabel…' : '正在搜索$_kindLabel…');
    final listCard = _skeletonListCard(c, msg);
    final detailCard = _skeletonDetailCard(c);
    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 920;
        if (!wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(height: 390, child: listCard),
              const SizedBox(height: 12),
              SizedBox(height: 350, child: detailCard),
            ],
          );
        }
        return SizedBox(
          height: 470,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(flex: 3, child: listCard),
              const SizedBox(width: 14),
              Expanded(flex: 2, child: detailCard),
            ],
          ),
        );
      },
    );
  }

  /// 骨架屏色块：中性底 + 强调色高光，亮暗主题与自定义强调色自适应。
  Widget _skeletonBar(
    McColors c, {
    double? width,
    double height = 12,
    double radius = 6,
    bool accent = false,
  }) {
    final base = accent
        ? c.grass.withValues(alpha: 0.16)
        : Color.lerp(c.card, c.text, 0.09)!;
    final highlight = accent
        ? c.grass.withValues(alpha: 0.32)
        : Color.lerp(c.card, c.text, 0.17)!;
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [base, highlight, base],
          stops: const [0.1, 0.5, 0.9],
        ),
      ),
    );
  }

  Widget _skeletonListCard(McColors c, String msg) {
    final rows = [
      for (var i = 0; i < 6; i++)
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 9),
          child: Row(
            children: [
              _skeletonBar(c, width: 38, height: 38, radius: 10, accent: true),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _skeletonBar(c, width: 150 + (i % 3) * 46, height: 13),
                    const SizedBox(height: 8),
                    _skeletonBar(c, width: 220 + (i % 2) * 60, height: 9),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              _skeletonBar(c, width: 54, height: 22, radius: 11),
            ],
          ),
        ),
    ];
    return TweenAnimationBuilder<double>(
      key: const Key('download_loading_skeleton'),
      tween: Tween<double>(begin: 0, end: 1),
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOut,
      builder: (context, t, child) => Opacity(
        opacity: 0.55 + 0.45 * t,
        child: Transform.translate(offset: Offset(0, 4 * (1 - t)), child: child),
      ),
      child: Container(
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.line2),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 顶部细进度条：强调色随主题/自定义强调色变化。
            LinearProgressIndicator(
              minHeight: 3,
              color: c.grass,
              backgroundColor: c.grass.withValues(alpha: 0.14),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 11, 16, 10),
              child: Row(
                children: [
                  Container(
                    width: 3,
                    height: 13,
                    decoration: BoxDecoration(
                      color: c.grass,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Text(
                    _listTitle,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                      color: c.text,
                    ),
                  ),
                  const Spacer(),
                  SizedBox(
                    width: 13,
                    height: 13,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: c.grass,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      msg,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: c.grassDeep,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Divider(height: 1, color: c.line2),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: rows,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _skeletonDetailCard(McColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              _skeletonBar(c, width: 52, height: 52, radius: 13, accent: true),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _skeletonBar(c, width: 170, height: 16),
                    const SizedBox(height: 9),
                    _skeletonBar(c, width: 108, height: 10),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              for (final w in const [58.0, 72.0, 48.0]) ...[
                _skeletonBar(c, width: w, height: 22, radius: 11, accent: true),
                const SizedBox(width: 7),
              ],
            ],
          ),
          const SizedBox(height: 16),
          Divider(height: 1, color: c.line2),
          const SizedBox(height: 16),
          for (final f in const [1.0, 0.92, 0.78, 0.86, 0.55]) ...[
            FractionallySizedBox(
              alignment: Alignment.centerLeft,
              widthFactor: f,
              child: _skeletonBar(c, height: 10),
            ),
            const SizedBox(height: 11),
          ],
          const Spacer(),
          Container(
            height: 42,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  c.grass.withValues(alpha: 0.22),
                  c.grass.withValues(alpha: 0.12),
                ],
              ),
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.grass.withValues(alpha: 0.30)),
            ),
            alignment: Alignment.center,
            child: _skeletonBar(c, width: 96, height: 12, accent: true),
          ),
        ],
      ),
    );
  }

  Widget _emptyPanel(McColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 24),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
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
          const SizedBox(height: 18),
          Icon(Icons.search_off_outlined, size: 30, color: c.muted),
          const SizedBox(height: 10),
          Text(
            _query.text.trim().isEmpty
                ? !_browseTried
                      ? '输入名称或中文名开始搜索，例如「jei」「物品管理器」'
                      : _platform == CenterPlatform.mcmod
                      ? 'MC百科只支持关键词检索，输入名称后搜索'
                      : '暂时没取到热门$_kindLabel，可点「重试」或直接搜索关键词'
                : '没有找到匹配结果，试试换个关键词或放宽筛选条件',
            style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.5),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 14),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            alignment: WrapAlignment.center,
            children: [
              if (_browseTried &&
                  _query.text.trim().isEmpty &&
                  _platform != CenterPlatform.mcmod)
                FilledButton.tonalIcon(
                  onPressed: _busy ? null : () => _browse(),
                  icon: const Icon(Icons.refresh, size: 14),
                  label: const Text('重试', style: TextStyle(fontSize: 11)),
                ),
              OutlinedButton.icon(
                onPressed: () => _onFilterChanged(_resetFilterValues),
                icon: const Icon(Icons.restart_alt, size: 14),
                label: const Text('重置筛选', style: TextStyle(fontSize: 11)),
              ),
              FilledButton.tonalIcon(
                onPressed: () =>
                    _onFilterChanged(() => _platform = CenterPlatform.both),
                icon: const Icon(Icons.public, size: 14),
                label: const Text('切换到双平台', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
        ],
      ),
    );
  }

}
