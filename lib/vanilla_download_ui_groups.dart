// ignore_for_file: invalid_use_of_protected_member
part of 'vanilla_download_tab.dart';

extension _VanillaDownloadTabUiGroups on _VanillaDownloadTabState {
  Widget _pageHeader(McColors c) {
    final working = _busy || _loaderBusy;
    final label = _status.isNotEmpty
        ? _status
        : _versions.isEmpty
        ? '等待获取版本清单'
        : '版本清单已更新';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '下载',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: c.text,
                  height: 1.15,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '安装原版游戏，再按需要添加 Forge、NeoForge、Fabric 或 OptiFine。',
                style: TextStyle(fontSize: 12.5, color: c.muted),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: c.line2),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: working || _loading || _loadError.isNotEmpty
                        ? (_loadError.isNotEmpty ? c.red : c.grass)
                        : c.grass,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: c.text2,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: _loading || working
              ? null
              : () => _loadVersions(force: true),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            minimumSize: const Size(0, 34),
          ),
          icon: Icon(Icons.refresh, size: 15, color: c.text2),
          label: Text('刷新', style: TextStyle(fontSize: 11.5, color: c.text2)),
        ),
      ],
    );
  }

  Widget _errorPanel(McColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 26, 20, 26),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        children: [
          Icon(Icons.wifi_off_outlined, size: 30, color: c.muted),
          const SizedBox(height: 10),
          Text(
            '版本清单获取失败：$_loadError\n检查网络，或点下方「重试」重新获取。',
            style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.6),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: () => _loadVersions(force: true),
            icon: const Icon(Icons.refresh, size: 14),
            label: const Text('重试', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }

  Widget _versionGroups(McColors c, {required int crossAxisCount}) {
    final grouped = groupVanillaVersions(_versions);
    final release = grouped[VanillaGroup.release] ?? const <RemoteVersion>[];
    final snapshot = grouped[VanillaGroup.snapshot] ?? const <RemoteVersion>[];
    final ancient = grouped[VanillaGroup.ancient] ?? const <RemoteVersion>[];
    final fools = grouped[VanillaGroup.aprilFools] ?? const <RemoteVersion>[];
    return GridView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: crossAxisCount,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        mainAxisExtent: crossAxisCount == 1 ? 292 : 282,
      ),
      children: [
        _groupPanel(
          c,
          '最新正式版',
          release,
          previewLimit: 3,
          pendingText: '正在获取最新正式版…',
          tagOf: (i, _) => i == 0 ? '最新发布' : '正式版',
        ),
        _groupPanel(
          c,
          '预览与快照',
          snapshot,
          previewLimit: 3,
          tagOf: (_, v) =>
              (v.id.contains('pre') || v.id.contains('rc')) ? '预览' : '快照',
        ),
        _groupPanel(
          c,
          '经典版本',
          ancient,
          previewLimit: 5,
          tagOf: (i, _) => i < 2 ? '热门' : '经典',
        ),
        _groupPanel(
          c,
          '历史与愚人节',
          fools,
          previewLimit: 3,
          tagOf: (_, _) => '愚人节',
        ),
      ],
    );
  }

  Widget _groupPanel(
    McColors c,
    String title,
    List<RemoteVersion> allItems, {
    required int previewLimit,
    String? pendingText,
    required String Function(int index, RemoteVersion v) tagOf,
  }) {
    final pending = _versions.isEmpty;
    final items = allItems.take(previewLimit).toList();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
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
                title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              const SizedBox(width: 8),
              if (pending)
                Text('获取中…', style: TextStyle(fontSize: 10.5, color: c.muted))
              else
                Text(
                  '${allItems.length} 个',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              const Spacer(),
              if (!pending && allItems.length > previewLimit)
                InkWell(
                  key: Key('vanilla_group_all_$title'),
                  borderRadius: BorderRadius.circular(6),
                  onTap: () =>
                      _showAllVersionsDialog(title, allItems, tagOf),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '查看全部',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: c.grassDeep,
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 14,
                          color: c.grassDeep,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (items.isEmpty)
            Expanded(
              child: pending && pendingText != null
                  ? Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: c.grass,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              pendingText,
                              style: TextStyle(fontSize: 11, color: c.muted),
                            ),
                          ),
                        ],
                      ),
                    )
                  : Center(
                      child: Text(
                        pending ? '正在获取版本清单…' : '暂无该类型版本',
                        style: TextStyle(fontSize: 11, color: c.muted),
                      ),
                    ),
            )
          else
            Expanded(
              child: SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                child: Column(
                  children: [
                    for (var i = 0; i < items.length; i++)
                      _versionRow(c, items[i], tagOf(i, items[i])),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 完整版本清单：支持搜索、滚动查看该分组全部版本并点选。
  Future<void> _showAllVersionsDialog(
    String title,
    List<RemoteVersion> allItems,
    String Function(int index, RemoteVersion v) tagOf,
  ) async {
    final chosen = await showDialog<RemoteVersion>(
      context: context,
      builder: (_) => _VersionListDialog(
        title: title,
        allItems: allItems,
        tagOf: tagOf,
        selectedId: _picked?.id,
      ),
    );
    if (chosen != null && mounted) _selectVersion(chosen);
  }
}
