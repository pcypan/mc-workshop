/// 下载中心「更多整合包」弹窗：按分类手动抓取公开整合包链接 + 网盘分享链接。
///
/// 打开页面时不自动抓取；用户点分类后才请求对应分类的第 1 页，
/// 每页 20 条，支持上一页/下一页与刷新。
/// 只读浏览：每条链接点击后用 [onOpenBrowser] 转跳系统浏览器，不在软件内下载。
library;

import 'package:material_ui/material_ui.dart';

import '../core/web_launcher.dart' show openWebUrl;
import '../launcher/modpack_link_crawler.dart'
    show
        ModpackCrawlResult,
        ModpackLink,
        kModpackCategories,
        crawlModpackLinks;
import 'theme.dart' show McColors;

/// 供测试注入抓取函数；默认走真实爬虫。
typedef ModpackCrawler = Future<ModpackCrawlResult> Function({
  required String category,
  required int page,
  required int pageSize,
});

/// 每页条数（与需求一致）。
const int kModpackPageSize = 20;

/// 打开「更多整合包」弹窗。
Future<void> showModpackMoreDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const ModpackMoreDialog(),
  );
}

class ModpackMoreDialog extends StatefulWidget {
  const ModpackMoreDialog({super.key, this.crawler});

  /// 仅测试使用：注入假爬虫，避免 widget 测试触碰真实网络。
  final ModpackCrawler? crawler;

  @override
  State<ModpackMoreDialog> createState() => _ModpackMoreDialogState();
}

class _ModpackMoreDialogState extends State<ModpackMoreDialog> {
  String? _category; // null = 尚未选择分类，不抓取
  int _page = 1;
  bool _loading = false;
  ModpackCrawlResult? _result;
  Object? _fatal;

  Future<void> _load(String category, int page) async {
    setState(() {
      _category = category;
      _page = page;
      _loading = true;
      _fatal = null;
      _result = null;
    });
    try {
      final crawler = widget.crawler ?? crawlModpackLinks;
      final result = await crawler(
        category: category,
        page: page,
        pageSize: kModpackPageSize,
      );
      if (!mounted) return;
      setState(() {
        _result = result;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _fatal = e;
        _loading = false;
      });
    }
  }

  void _refresh() {
    final category = _category;
    if (category == null || _loading) return;
    _load(category, _page);
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final result = _result;
    final links = result?.links ?? const <ModpackLink>[];
    final categoryLabel = kModpackCategories
        .where((e) => e.$2 == _category)
        .map((e) => e.$1)
        .firstOrNull;

    return Dialog(
      backgroundColor: c.card,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      child: SizedBox(
        width: 680,
        height: 540,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 标题栏
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.line2)),
              ),
              child: Row(
                children: [
                  Icon(Icons.travel_explore_outlined, size: 16, color: c.grass),
                  const SizedBox(width: 8),
                  Text(
                    '更多整合包',
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w600,
                      color: c.text,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '公开来源 · 点击跳转浏览器',
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
                  const Spacer(),
                  IconButton(
                    tooltip: '刷新当前分类',
                    icon: const Icon(Icons.refresh, size: 16),
                    onPressed: (_category == null || _loading) ? null : _refresh,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                  const SizedBox(width: 14),
                  IconButton(
                    tooltip: '关闭',
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: () => Navigator.of(context).pop(),
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(),
                  ),
                ],
              ),
            ),
            // 分类选项：点击才抓取
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final (label, key) in kModpackCategories)
                    _FilterChip(
                      key: ValueKey('filter_$key'),
                      label: label,
                      selected: _category == key,
                      onTap: _loading ? null : () => _load(key, 1),
                    ),
                ],
              ),
            ),
            // 状态行：页码 / 条数 / 部分源失败提示
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 9, 16, 0),
              child: Text(
                _statusText(categoryLabel, links.length, result),
                style: TextStyle(fontSize: 11, color: c.muted),
                maxLines: 2,
              ),
            ),
            // 主体
            Expanded(child: _buildBody(c, links)),
            // 分页栏
            if (_category != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: c.line2)),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _PageButton(
                      label: '上一页',
                      icon: Icons.chevron_left,
                      enabled: !_loading && _page > 1,
                      onTap: () => _load(_category!, _page - 1),
                    ),
                    const SizedBox(width: 18),
                    Text(
                      '第 $_page 页',
                      style: TextStyle(fontSize: 12, color: c.text2),
                    ),
                    const SizedBox(width: 18),
                    _PageButton(
                      label: '下一页',
                      icon: Icons.chevron_right,
                      enabled: !_loading && result?.hasMore == true,
                      onTap: () => _load(_category!, _page + 1),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _statusText(
    String? categoryLabel,
    int count,
    ModpackCrawlResult? result,
  ) {
    if (_category == null) return '请选择一个分类开始抓取，每页 $kModpackPageSize 条。';
    if (_loading) return '正在抓取 $categoryLabel 第 $_page 页…';
    if (_fatal != null) return '抓取失败，可点右上角刷新重试。';
    if (result == null) return '暂无数据。';
    final base = '$categoryLabel · 第 $_page 页 · 本页 $count 条';
    if (result.errors.isEmpty) return '$base。';
    return '$base。部分来源暂时不可用：${result.errors.keys.join('、')}。';
  }

  Widget _buildBody(McColors c, List<ModpackLink> shown) {
    if (_category == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.category_outlined, size: 30, color: c.muted),
            const SizedBox(height: 10),
            Text('选择一个分类开始抓取', style: TextStyle(fontSize: 12, color: c.text2)),
            const SizedBox(height: 4),
            Text(
              '全部 / Modrinth / CurseForge / MC百科 / 网盘',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ),
      );
    }
    if (_loading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(strokeWidth: 2),
            const SizedBox(height: 12),
            Text('正在抓取整合包链接…', style: TextStyle(fontSize: 12, color: c.muted)),
          ],
        ),
      );
    }
    if (_fatal != null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.cloud_off_outlined, size: 28, color: c.muted),
            const SizedBox(height: 8),
            Text('抓取失败：$_fatal', style: TextStyle(fontSize: 12, color: c.text2)),
            const SizedBox(height: 10),
            OutlinedButton(onPressed: _refresh, child: const Text('重试')),
          ],
        ),
      );
    }
    if (shown.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.inbox_outlined, size: 28, color: c.muted),
            const SizedBox(height: 8),
            Text('该分类本页暂无结果', style: TextStyle(fontSize: 12, color: c.muted)),
            const SizedBox(height: 10),
            OutlinedButton(onPressed: _refresh, child: const Text('重试')),
          ],
        ),
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
      itemCount: shown.length,
      separatorBuilder: (_, _) => const SizedBox(height: 6),
      itemBuilder: (_, i) => _LinkTile(c, shown[i]),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    super.key,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(5),
      onTap: onTap,
      child: Container(
        height: 26,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: selected ? c.grassSoft : Colors.transparent,
          border: Border.all(color: selected ? c.grassDeep : c.line),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Center(
          child: Text(
            label,
            style: TextStyle(fontSize: 11, color: selected ? c.grass : c.muted),
          ),
        ),
      ),
    );
  }
}

class _PageButton extends StatelessWidget {
  const _PageButton({
    required this.label,
    required this.icon,
    required this.enabled,
    required this.onTap,
  });

  final String label;
  final IconData icon;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(5),
      onTap: enabled ? onTap : null,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          border: Border.all(color: enabled ? c.line2 : c.line2.withValues(alpha: 0.4)),
          borderRadius: BorderRadius.circular(5),
        ),
        child: Row(
          children: [
            Icon(icon, size: 14, color: enabled ? c.grass : c.muted),
            const SizedBox(width: 3),
            Text(label, style: TextStyle(fontSize: 11, color: enabled ? c.text2 : c.muted)),
          ],
        ),
      ),
    );
  }
}

class _LinkTile extends StatelessWidget {
  const _LinkTile(this.c, this.link);

  final McColors c;
  final ModpackLink link;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: c.card2,
      borderRadius: BorderRadius.circular(7),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: () => openWebUrl(link.url),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          decoration: BoxDecoration(
            border: Border.all(color: c.line2),
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            children: [
              Icon(
                link.source == 'netdisk'
                    ? Icons.cloud_download_outlined
                    : Icons.inventory_2_outlined,
                size: 16,
                color: link.source == 'netdisk' ? c.diamond : c.grass,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: c.grassSoft,
                            borderRadius: BorderRadius.circular(3),
                          ),
                          child: Text(
                            link.sourceLabel,
                            style: TextStyle(fontSize: 9.5, color: c.grassDeep),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            link.title,
                            style: TextStyle(fontSize: 12, color: c.text),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                    if (link.description.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        link.description,
                        style: TextStyle(fontSize: 10.5, color: c.muted),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(Icons.open_in_new, size: 14, color: c.muted),
            ],
          ),
        ),
      ),
    );
  }
}
