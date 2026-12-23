import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'core/stats/stats.dart';
import 'main.dart';
import 'ui/widgets.dart';

/// Stats dashboard tab: summary cards + recent records + trend.
class StatsTab extends StatefulWidget {
  final AppConfig cfg;
  const StatsTab({super.key, required this.cfg});

  @override
  State<StatsTab> createState() => _StatsTabState();
}

class _StatsTabState extends State<StatsTab> {
  List<StatsEntry> _entries = [];
  bool _loading = true;

  StatsStore get _store =>
      StatsStore('${widget.cfg.dataDir}${Platform.pathSeparator}stats.json');

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  void _refresh() {
    setState(() {
      _entries = _store.loadAll();
      _loading = false;
    });
  }

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空统计'),
        content: const Text('确定要删除全部统计记录吗？此操作不可恢复。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('清空'),
          ),
        ],
      ),
    );
    if (ok == true) {
      _store.clear();
      _refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_entries.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.insights_outlined, size: 56, color: scheme.outline),
            const SizedBox(height: 12),
            const Text('暂无统计记录', style: TextStyle(fontSize: 16)),
            const SizedBox(height: 6),
            Text(
              '完成一次汉化（单文件 / 批量 / 整合包）后，这里会展示累计数据。',
              style: TextStyle(fontSize: 13, color: scheme.outline),
            ),
          ],
        ),
      );
    }

    final now = DateTime.now();
    final today = [
      for (final e in _entries)
        if (_isSameDay(e.time, now)) e,
    ];

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 指标条（预览稿里的 .kpis）
          McKpiStrip(
            items: [
              ('累计汉化', '${_entries.length}', '次'),
              ('累计模组', '${_sum(_entries, (e) => e.mods)}', '个'),
              ('累计词条', '${_sum(_entries, (e) => e.keys)}', '条'),
              ('累计翻译', '${_sum(_entries, (e) => e.translated)}', '条'),
              ('今日次数', '${today.length}', '次'),
            ],
          ),
          const SizedBox(height: 16),
          // recent trend (last 14 days)
          Text(
            '近 14 天趋势',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w600,
              color: scheme.onSurface,
            ),
          ),
          const SizedBox(height: 8),
          _TrendChart(entries: _entries, bars: 14, scheme: scheme),
          const SizedBox(height: 16),
          // recent records table
          Row(
            children: [
              Text(
                '最近记录（最新 ${_entries.length > 50 ? 50 : _entries.length} 条）',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                ),
              ),
              const Spacer(),
              IconButton(
                tooltip: '清空统计',
                onPressed: _clear,
                icon: const Icon(Icons.delete_outline, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Expanded(
            child: Card(
              clipBehavior: Clip.antiAlias,
              child: ListView.separated(
                itemCount: _entries.length > 50 ? 50 : _entries.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, i) {
                  final e = _entries[i];
                  return _row(scheme, e);
                },
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(ColorScheme scheme, StatsEntry e) {
    final src = switch (e.source) {
      'single' => '单文件',
      'batch' => '批量',
      'modpack' => '整合包',
      'download' => '下载',
      _ => e.source,
    };
    final timeStr = _fmtTime(e.time);
    return ListTile(
      dense: true,
      leading: Icon(_sourceIcon(e.source), size: 20, color: scheme.primary),
      title: Text(
        e.detail == null || e.detail!.isEmpty
            ? '$src · ${e.mods} 个模组'
            : '$src · ${e.detail}',
        style: const TextStyle(fontSize: 13.5),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        '$timeStr · ${e.keys} 条词条 · 翻译 ${e.translated} 条'
        '${e.glossaryHit > 0 ? ' · 术语表命中 ${e.glossaryHit}' : ''}'
        ' · ${_fmtDuration(e.durationMs)}',
        style: TextStyle(fontSize: 12, color: scheme.outline),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Text(
        src,
        style: TextStyle(fontSize: 12, color: scheme.primary),
      ),
    );
  }

  IconData _sourceIcon(String s) => switch (s) {
    'single' => Icons.description_outlined,
    'batch' => Icons.playlist_play,
    'modpack' => Icons.inventory_2_outlined,
    'download' => Icons.download_outlined,
    _ => Icons.insights,
  };

  static int _sum(List<StatsEntry> list, int Function(StatsEntry) f) {
    var t = 0;
    for (final e in list) {
      t += f(e);
    }
    return t;
  }

  static bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String _fmtDuration(int ms) {
    final s = ms ~/ 1000;
    if (s < 60) return '$s 秒';
    final m = s ~/ 60;
    if (m < 60) return '$m 分 ${s % 60} 秒';
    final h = m ~/ 60;
    return '$h 时 ${m % 60} 分';
  }

  static String _fmtTime(DateTime t) {
    String two(int n) => n.toString().padLeft(2, '0');
    return '${t.year}-${two(t.month)}-${two(t.day)} '
        '${two(t.hour)}:${two(t.minute)}';
  }
}

/// Simple bar chart of last N days entry counts.
class _TrendChart extends StatelessWidget {
  final List<StatsEntry> entries;
  final int bars;
  final ColorScheme scheme;
  const _TrendChart({
    required this.entries,
    required this.bars,
    required this.scheme,
  });

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    // day buckets: index 0 = oldest, last = today
    final days = <DateTime>[
      for (var i = bars - 1; i >= 0; i--)
        DateTime(now.year, now.month, now.day).subtract(Duration(days: i)),
    ];
    final counts = List<int>.filled(bars, 0);
    for (final e in entries) {
      for (var i = 0; i < bars; i++) {
        if (_sameDay(e.time, days[i])) counts[i]++;
      }
    }
    final maxC = counts.reduce((a, b) => a > b ? a : b);
    final labelW = 52.0;
    final rowH = 132.0;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < bars; i++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Text(
                      counts[i] == 0 ? '' : '${counts[i]}',
                      style: TextStyle(fontSize: 10, color: scheme.outline),
                    ),
                    const SizedBox(height: 2),
                    Container(
                      height: maxC == 0
                          ? 2
                          : (counts[i] / maxC * (rowH - 26)).clamp(
                              2,
                              rowH - 26,
                            ),
                      width: 14,
                      decoration: BoxDecoration(
                        color: counts[i] == 0
                            ? scheme.surfaceContainerHighest
                            : scheme.primary,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(3),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          if (bars == 14) ...[
            const SizedBox(width: 8),
            // day labels for every other day
            SizedBox(
              width: labelW,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  for (var i = 0; i < bars; i += 2)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Text(
                        '${days[i].month}/${days[i].day}',
                        style: TextStyle(fontSize: 10, color: scheme.outline),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}
