// part of 同一 library：弹窗可直接访问主文件导入与公共类型。
part of 'vanilla_download_tab.dart';

/// 单个分组的全部版本清单弹窗，自管搜索框控制器生命周期。
class _VersionListDialog extends StatefulWidget {
  const _VersionListDialog({
    required this.title,
    required this.allItems,
    required this.tagOf,
    this.selectedId,
  });

  final String title;
  final List<RemoteVersion> allItems;
  final String Function(int index, RemoteVersion v) tagOf;
  final String? selectedId;

  @override
  State<_VersionListDialog> createState() => _VersionListDialogState();
}

class _VersionListDialogState extends State<_VersionListDialog> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final q = _search.text.trim().toLowerCase();
    final indexed = [
      for (var i = 0; i < widget.allItems.length; i++) (i, widget.allItems[i]),
    ];
    final shown = q.isEmpty
        ? indexed
        : indexed
            .where((e) => e.$2.id.toLowerCase().contains(q))
            .toList();
    return Dialog(
      key: const Key('vanilla_all_versions_dialog'),
      backgroundColor: c.card,
      insetPadding: const EdgeInsets.all(28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 660),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${widget.title} · 共 ${widget.allItems.length} 个',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: c.text,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    icon: Icon(Icons.close, size: 18, color: c.text2),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('vanilla_all_versions_search'),
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '搜索版本号，例如 1.20.1 / 24w14a',
                  prefixIcon: const Icon(Icons.search, size: 17),
                  suffixIcon: q.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.clear, size: 16),
                          onPressed: () {
                            _search.clear();
                            setState(() {});
                          },
                        ),
                ),
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.only(left: 2, bottom: 4),
                child: Text(
                  q.isEmpty
                      ? '按清单顺序排列，可滚动查看全部'
                      : '匹配 ${shown.length} 个版本',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ),
              Expanded(
                child: shown.isEmpty
                    ? Center(
                        child: Text(
                          '没有匹配的版本',
                          style: TextStyle(fontSize: 12, color: c.muted),
                        ),
                      )
                    : ListView.builder(
                        primary: false,
                        itemCount: shown.length,
                        itemBuilder: (_, i) {
                          final (origIndex, v) = shown[i];
                          return _row(
                            c,
                            v,
                            widget.tagOf(origIndex, v),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(McColors c, RemoteVersion v, String tag) {
    final selected = widget.selectedId == v.id;
    final primary = tag == '最新发布' || tag == '热门';
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: selected
            ? c.grassSoft.withValues(alpha: 0.55)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          key: Key('vanilla_dialog_version_row_${v.id}'),
          borderRadius: BorderRadius.circular(8),
          onTap: () => Navigator.of(context).pop(v),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    v.id,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: c.text,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (formatReleaseDate(v.releaseTime).isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: c.card2,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      formatReleaseDate(v.releaseTime),
                      style: TextStyle(fontSize: 9.5, color: c.muted),
                    ),
                  ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 58,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: primary ? c.grassSoft : c.card2,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        tag,
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w600,
                          color: primary ? c.grassDeep : c.text2,
                        ),
                        maxLines: 1,
                        softWrap: false,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
