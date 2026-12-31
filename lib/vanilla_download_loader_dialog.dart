// part of 同一 library：加载器版本选择弹窗。
part of 'vanilla_download_tab.dart';

/// 加载器版本选择弹窗：默认「自动最新」，也可搜索并指定具体版本。
class _LoaderVersionDialog extends StatefulWidget {
  const _LoaderVersionDialog({
    required this.label,
    required this.mcVersion,
    required this.selectedVersion,
    required this.loadVersions,
  });

  final String label;
  final String mcVersion;
  final String selectedVersion;
  final Future<List<String>> Function() loadVersions;

  @override
  State<_LoaderVersionDialog> createState() => _LoaderVersionDialogState();
}

class _LoaderVersionDialogState extends State<_LoaderVersionDialog> {
  final TextEditingController _search = TextEditingController();
  List<String> _versions = const [];
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final versions = await widget.loadVersions();
      if (!mounted) return;
      setState(() {
        _versions = versions;
        _loading = false;
        _failed = versions.isEmpty;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _versions = const [];
        _loading = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final q = _search.text.trim().toLowerCase();
    final shown = q.isEmpty
        ? _versions
        : _versions.where((v) => v.toLowerCase().contains(q)).toList();
    return Dialog(
      key: const Key('vanilla_loader_versions_dialog'),
      backgroundColor: c.card,
      insetPadding: const EdgeInsets.all(28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460, maxHeight: 560),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${widget.label} 加载器版本 · MC ${widget.mcVersion}',
                      style: TextStyle(
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                        color: c.text,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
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
                key: const Key('vanilla_loader_versions_search'),
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '搜索加载器版本号，例如 0.16.14 / 47.4.0',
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
              _autoRow(c),
              const SizedBox(height: 4),
              Divider(height: 1, color: c.line2),
              const SizedBox(height: 4),
              Expanded(child: _body(c, shown, q)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _autoRow(McColors c) {
    final selected = widget.selectedVersion.isEmpty;
    return Material(
      color: selected ? c.grassSoft.withValues(alpha: 0.55) : Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        key: const Key('vanilla_loader_version_auto'),
        borderRadius: BorderRadius.circular(8),
        onTap: () => Navigator.of(context).pop(''),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '自动选择最新版',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '默认推荐，安装时由启动器自动解析最新可用版本',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ],
                ),
              ),
              if (selected)
                Icon(Icons.check, size: 16, color: c.grassDeep)
              else
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: c.grassSoft,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '推荐',
                    style: TextStyle(
                      fontSize: 9.5,
                      fontWeight: FontWeight.w600,
                      color: c.grassDeep,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _body(McColors c, List<String> shown, String q) {
    if (_loading) {
      return Center(
        child: Text(
          '正在获取可用加载器版本…',
          style: TextStyle(fontSize: 12, color: c.muted),
        ),
      );
    }
    if (_failed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '获取版本列表失败，请检查网络后重试',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: _load,
              icon: const Icon(Icons.refresh, size: 15),
              label: const Text('重试'),
            ),
          ],
        ),
      );
    }
    if (shown.isEmpty) {
      return Center(
        child: Text(
          q.isEmpty ? '当前 MC 版本没有可用的加载器版本' : '没有匹配的版本',
          style: TextStyle(fontSize: 12, color: c.muted),
        ),
      );
    }
    return ListView.builder(
      primary: false,
      itemCount: shown.length,
      itemBuilder: (_, i) {
        final v = shown[i];
        final selected = widget.selectedVersion == v;
        final latest = i == 0 && q.isEmpty;
        return Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Material(
            color: selected
                ? c.grassSoft.withValues(alpha: 0.55)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              key: Key('vanilla_loader_version_$v'),
              borderRadius: BorderRadius.circular(8),
              onTap: () => Navigator.of(context).pop(v),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        v,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: selected
                              ? FontWeight.w700
                              : FontWeight.w600,
                          color: c.text,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (latest)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: c.grassSoft,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '最新',
                          style: TextStyle(
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                            color: c.grassDeep,
                          ),
                        ),
                      ),
                    if (selected) ...[
                      const SizedBox(width: 6),
                      Icon(Icons.check, size: 16, color: c.grassDeep),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
