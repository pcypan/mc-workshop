import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'core/stats/stats.dart';
import 'main.dart';
import 'ui/theme.dart';

/// 统计页（效果图 29）：指标条 + 近 14 天趋势卡 + 最近记录表。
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
    final c = McColors.of(context);
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final now = DateTime.now();
    final today = [
      for (final e in _entries)
        if (_isSameDay(e.time, now)) e,
    ];
    final todayLatest = today.isEmpty
        ? '最近 暂无'
        : '最近 ${_two(today.first.time.hour)}:${_two(today.first.time.minute)}';
    final totalMods = _sum(_entries, (e) => e.mods);
    final totalKeys = _sum(_entries, (e) => e.keys);
    final totalTranslated = _sum(_entries, (e) => e.translated);

    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '工具',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: c.text,
              height: 1.15,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '查看汉化次数、处理量、近 14 天趋势和最近记录。',
            style: TextStyle(fontSize: 12.5, color: c.muted),
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              _kpi(c, '累计汉化', '${_entries.length}', '次', '单文件 / 批量 / 整合包'),
              const SizedBox(width: 10),
              _kpi(c, '累计模组', '$totalMods', '个', '按任务统计'),
              const SizedBox(width: 10),
              _kpi(c, '累计词条', '$totalKeys', '条', '扫描到的有效文本'),
              const SizedBox(width: 10),
              _kpi(c, '实际新译', '$totalTranslated', '条', '含在线与 AI 翻译'),
              const SizedBox(width: 10),
              _kpi(c, '今日次数', '${today.length}', '次', todayLatest),
            ],
          ),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.line2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '近 14 天趋势',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 10),
                _TrendChart(entries: _entries, bars: 14, c: c),
              ],
            ),
          ),
          const SizedBox(height: 16),
          Row(
            children: [
              Text(
                '最近记录',
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              const Spacer(),
              Text(
                '显示最近 50 条 · 可清空统计',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
              const SizedBox(width: 6),
              TextButton.icon(
                onPressed: _entries.isEmpty ? null : _clear,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const Icon(Icons.delete_outline, size: 14),
                label: const Text('清空统计', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: c.line2),
            ),
            child: _entries.isEmpty
                ? Padding(
                    padding: const EdgeInsets.symmetric(vertical: 34),
                    child: Column(
                      children: [
                        Icon(Icons.insights_outlined, size: 34, color: c.muted),
                        const SizedBox(height: 8),
                        Text(
                          '暂无统计记录',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            color: c.text2,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '完成一次汉化（单文件 / 批量 / 整合包）后，这里会展示累计数据和最近记录。',
                          style: TextStyle(fontSize: 11.5, color: c.muted),
                        ),
                      ],
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _tableHeader(c),
                      Divider(height: 1, color: c.line2),
                      for (
                        var i = 0;
                        i < (_entries.length > 50 ? 50 : _entries.length);
                        i++
                      ) ...[
                        _row(c, _entries[i], now),
                        if (i <
                            (_entries.length > 50 ? 50 : _entries.length) - 1)
                          Divider(height: 1, color: c.line2),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _kpi(
    McColors c,
    String label,
    String value,
    String unit,
    String caption,
  ) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.fromLTRB(13, 11, 13, 11),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(color: c.line2),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(fontSize: 10.5, color: c.muted)),
            const SizedBox(height: 5),
            Row(
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Flexible(
                  child: Text(
                    value,
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: c.text,
                      height: 1,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 3),
                Text(
                  unit,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: c.text2,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              caption,
              style: TextStyle(fontSize: 9.5, color: c.muted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
      ),
    );
  }

  Widget _tableHeader(McColors c) {
    final style = TextStyle(
      fontSize: 10.5,
      fontWeight: FontWeight.w600,
      color: c.muted,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 9, 14, 9),
      child: Row(
        children: [
          Expanded(flex: 3, child: Text('任务', style: style)),
          Expanded(flex: 3, child: Text('详情', style: style)),
          Expanded(flex: 2, child: Text('处理量', style: style)),
          Expanded(flex: 2, child: Text('时间', style: style)),
          SizedBox(width: 82, child: Text('结果', style: style)),
        ],
      ),
    );
  }

  Widget _row(McColors c, StatsEntry e, DateTime now) {
    final src = switch (e.source) {
      'single' => '单文件',
      'batch' => '批量',
      'modpack' => '整合包',
      'download' => '下载',
      _ => e.source.isEmpty ? '任务' : e.source,
    };
    final task = e.detail == null || e.detail!.isEmpty
        ? '$src · ${e.mods} 个模组'
        : '$src · ${e.detail}';
    final detail =
        '翻译 ${e.translated} 条'
        '${e.glossaryHit > 0 ? ' · 术语命中 ${e.glossaryHit}' : ''}'
        ' · 用时 ${_fmtDuration(e.durationMs)}';
    final timeStr = _friendlyTime(e.time, now);
    final cell = TextStyle(fontSize: 11.5, color: c.text2);
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(
              task,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              detail,
              style: cell,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              '${e.keys} 条词条',
              style: cell,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              timeStr,
              style: TextStyle(fontSize: 11, color: c.muted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SizedBox(
            width: 82,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: c.grassSoft,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  e.source == 'download' ? '已完成' : '已生成结果',
                  style: TextStyle(
                    fontSize: 9.5,
                    fontWeight: FontWeight.w600,
                    color: c.grassDeep,
                  ),
                  maxLines: 1,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  static int _sum(List<StatsEntry> list, int Function(StatsEntry) f) {
    var t = 0;
    for (final e in list) {
      t += f(e);
    }
    return t;
  }

  static bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  static String _friendlyTime(DateTime t, DateTime now) {
    if (_isSameDay(t, now)) return '今天 ${_two(t.hour)}:${_two(t.minute)}';
    final y = DateTime(
      now.year,
      now.month,
      now.day,
    ).subtract(const Duration(days: 1));
    if (_isSameDay(t, y)) return '昨天 ${_two(t.hour)}:${_two(t.minute)}';
    if (t.year == now.year) return '${t.month} 月 ${t.day} 日';
    return '${t.year}-${_two(t.month)}-${_two(t.day)}';
  }

  static String _fmtDuration(int ms) {
    final s = ms ~/ 1000;
    if (s < 60) return '$s 秒';
    final m = s ~/ 60;
    if (m < 60) return '$m 分 ${s % 60} 秒';
    final h = m ~/ 60;
    return '$h 时 ${m % 60} 分';
  }
}

/// 近 14 天柱状趋势：顶部圆角蓝色柱 + 每根柱子下方日期标签。
class _TrendChart extends StatelessWidget {
  final List<StatsEntry> entries;
  final int bars;
  final McColors c;
  const _TrendChart({
    required this.entries,
    required this.bars,
    required this.c,
  });

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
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
    final maxC = counts.fold<int>(0, (a, b) => a > b ? a : b);
    const chartH = 128.0;
    return SizedBox(
      height: chartH + 20,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < bars; i++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    Container(
                      height: maxC == 0
                          ? 3
                          : (counts[i] / maxC * chartH).clamp(3, chartH),
                      decoration: BoxDecoration(
                        gradient: counts[i] == 0
                            ? null
                            : LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  c.grass,
                                  c.grass.withValues(alpha: 0.72),
                                ],
                              ),
                        color: counts[i] == 0 ? c.line2 : null,
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(4),
                        ),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '${days[i].month}.${days[i].day}',
                      style: TextStyle(fontSize: 9, color: c.muted),
                      maxLines: 1,
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}
