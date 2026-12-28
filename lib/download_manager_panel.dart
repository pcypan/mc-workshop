/// 独立「活动与下载」页（效果图 25）：统一展示下载/安装任务，右侧常用工具入口。
///
/// 数据来源是 [DownloadRegistry]（纯 Dart 单例），页面只负责展示和触发动作；
/// 这样从任何页面发起的下载都能在这里统一看到，切页不丢状态。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'launcher/download_manager.dart';
import 'launcher/download_registry.dart';
import 'ui/download_pause_button.dart';
import 'ui/theme.dart';

class DownloadManagerPanel extends StatefulWidget {
  final DownloadRegistry registry;
  final DownloadManager manager;
  final void Function(String msg)? onLog;

  /// 点击右侧「常用工具」时跳到对应页：备份与迁移 16、打包与分发 10、运行与诊断 17。
  final void Function(int tab)? onNavigate;

  DownloadManagerPanel({
    super.key,
    DownloadRegistry? registry,
    DownloadManager? manager,
    this.onLog,
    this.onNavigate,
  }) : registry = registry ?? DownloadRegistry.instance,
       // 必须用与业务下载方同一个 manager：_gates 存在 manager 实例上，
       // 另 new 一个会让「暂停」只改 UI 状态、底层下载仍在继续。
       manager =
           manager ??
           (registry == null
               ? DownloadManager.instance
               : DownloadManager(registry: registry));

  @override
  State<DownloadManagerPanel> createState() => _DownloadManagerPanelState();
}

class _DownloadManagerPanelState extends State<DownloadManagerPanel> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    widget.registry.addListener(_onChanged);
    // 速度是时间统计量：即使没有新的字节回报，也要定时重算 ETA。
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    widget.registry.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final sessions = widget.registry.sessions;
    final active = widget.registry.active;
    final totalSpeed = active.fold<double>(0, (a, e) => a + e.speedBps);
    final remaining = active.fold<int>(0, (a, e) => a + e.remainingFiles);

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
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
                      '继续正在进行的下载与任务，或处理备份、分发和诊断。',
                      style: TextStyle(fontSize: 12.5, color: c.muted),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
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
                        color: active.isNotEmpty ? c.grass : c.muted,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 7),
                    Text(
                      active.isEmpty ? '没有正在进行的活动' : '${active.length} 个活动正在进行',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: c.text2,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  flex: 7,
                  child: Container(
                    decoration: BoxDecoration(
                      color: c.card,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: c.line2),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 14, 10),
                          child: Row(
                            children: [
                              Text(
                                '活动',
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: FontWeight.w700,
                                  color: c.text,
                                ),
                              ),
                              const Spacer(),
                              Text(
                                '下载任务',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: c.muted,
                                ),
                              ),
                              const SizedBox(width: 6),
                              Text(
                                '· 下载与计算任务统一显示',
                                style: TextStyle(
                                  fontSize: 10.5,
                                  color: c.muted,
                                ),
                              ),
                              if (sessions.any((e) => !_isRunning(e))) ...[
                                const SizedBox(width: 6),
                                TextButton.icon(
                                  onPressed: () =>
                                      widget.registry.clearFinished(),
                                  style: TextButton.styleFrom(
                                    minimumSize: const Size(0, 26),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                    ),
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  icon: const Icon(
                                    Icons.cleaning_services_outlined,
                                    size: 13,
                                  ),
                                  label: const Text(
                                    '清除已完成',
                                    style: TextStyle(fontSize: 10.5),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                          child: Row(
                            children: [
                              _metric(c, '进行中', '${active.length}'),
                              _metric(c, '剩余文件', '$remaining'),
                              _metric(c, '总速度', _fmtSpeed(totalSpeed)),
                              _metric(c, '历史任务', '${sessions.length}'),
                            ],
                          ),
                        ),
                        Divider(height: 1, color: c.line2),
                        Expanded(
                          child: sessions.isEmpty
                              ? Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Icon(
                                        Icons.cloud_download_outlined,
                                        size: 34,
                                        color: c.muted,
                                      ),
                                      const SizedBox(height: 8),
                                      Text(
                                        '还没有下载任务',
                                        style: TextStyle(
                                          fontSize: 13,
                                          fontWeight: FontWeight.w600,
                                          color: c.text2,
                                        ),
                                      ),
                                      const SizedBox(height: 3),
                                      Text(
                                        '在游戏中心「补全文件」或安装原版后，进度会显示在这里',
                                        style: TextStyle(
                                          fontSize: 11,
                                          color: c.muted,
                                        ),
                                      ),
                                    ],
                                  ),
                                )
                              : ListView.builder(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    4,
                                    16,
                                    12,
                                  ),
                                  itemCount: sessions.length,
                                  itemBuilder: (ctx, i) {
                                    final s = sessions[i];
                                    final last = i == sessions.length - 1;
                                    return Column(
                                      children: [
                                        _sessionCard(c, s),
                                        if (!last)
                                          Divider(height: 1, color: c.line2),
                                      ],
                                    );
                                  },
                                ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 14),
                LayoutBuilder(
                  builder: (context, cons) => SizedBox(
                    width: cons.maxWidth < 900 ? 260 : 330,
                    child: _toolsCard(c),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metric(McColors c, String label, String value) {
    return Expanded(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          children: [
            Text(
              value,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(width: 5),
            Text(label, style: TextStyle(fontSize: 10.5, color: c.muted)),
          ],
        ),
      ),
    );
  }

  Widget _toolsCard(McColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 13, 14, 12),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '常用工具',
            style: TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '需要时再打开，常用数据与诊断集中在这里。',
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
          const SizedBox(height: 10),
          _toolRow(
            c,
            icon: Icons.storage_outlined,
            title: '备份与迁移',
            subtitle: '存档、实例配置与模组、应用数据',
            tab: 16,
          ),
          _toolRow(
            c,
            icon: Icons.inventory_2_outlined,
            title: '打包与分发',
            subtitle: '完整包、分享包与增量更新',
            tab: 29,
          ),
          _toolRow(
            c,
            icon: Icons.health_and_safety_outlined,
            title: '运行与诊断',
            subtitle: '失败队列、应用日志与脱敏诊断包',
            tab: 21,
          ),
        ],
      ),
    );
  }

  Widget _toolRow(
    McColors c, {
    required IconData icon,
    required String title,
    required String subtitle,
    required int tab,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: widget.onNavigate == null
              ? null
              : () => widget.onNavigate!(tab),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: c.page.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(9),
                    border: Border.all(color: c.line2),
                  ),
                  child: Icon(icon, size: 17, color: c.grass),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w700,
                          color: c.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(fontSize: 10.5, color: c.muted),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                Icon(Icons.chevron_right, size: 17, color: c.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }

  bool _isRunning(DownloadSession s) =>
      s.status == DownloadSessionStatus.running ||
      s.status == DownloadSessionStatus.paused;

  /// 仅「安装型阶段会话」按步骤数显示：各阶段 total 都是 1（占位），
  /// 真实下载会话 total 是字节/文件数，应保留速度显示。
  bool _isStaged(DownloadSession s) =>
      s.items.isNotEmpty &&
      s.items.every((e) => e.id.startsWith('stage:')) &&
      s.bytesTotal <= s.items.length;

  Widget _sessionCard(McColors c, DownloadSession s) {
    final ratio = s.ratio;
    final staged = _isStaged(s);
    final paused = widget.manager.isSessionPaused(s);
    final statusLabel = paused
        ? '已暂停'
        : switch (s.status) {
            DownloadSessionStatus.running => (staged ? '安装中' : '下载中'),
            DownloadSessionStatus.paused => '已暂停',
            DownloadSessionStatus.done => '已完成',
            DownloadSessionStatus.failed => '部分失败',
            DownloadSessionStatus.cancelled => '已取消',
          };
    final statusColor = paused
        ? c.gold
        : switch (s.status) {
            DownloadSessionStatus.running => c.grass,
            DownloadSessionStatus.paused => c.gold,
            DownloadSessionStatus.done => c.grassDeep,
            DownloadSessionStatus.failed => c.red,
            DownloadSessionStatus.cancelled => c.muted,
          };
    final eta = s.etaSeconds;
    final iconBg = paused
        ? c.gold.withValues(alpha: 0.14)
        : s.status == DownloadSessionStatus.done
        ? c.grassSoft
        : c.grassSoft.withValues(alpha: 0.7);
    final iconColor = paused
        ? c.gold
        : s.status == DownloadSessionStatus.done
        ? c.grassDeep
        : c.grass;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: iconBg,
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  s.status == DownloadSessionStatus.done
                      ? Icons.inventory_2_outlined
                      : Icons.download_outlined,
                  size: 18,
                  color: iconColor,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      s.label,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: c.text,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      staged
                          ? '${s.doneFiles}/${s.totalFiles} 阶段'
                                '${s.failedFiles > 0 ? ' · ${s.failedFiles} 失败' : ''}'
                          : '${s.doneFiles}/${s.totalFiles} 文件'
                                '${s.failedFiles > 0 ? ' · ${s.failedFiles} 失败' : ''}'
                                ' · ${_fmtBytes(s.bytesDone)} / ${_fmtBytes(s.bytesTotal)}',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Text(
                statusLabel,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  color: statusColor,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Padding(
            padding: const EdgeInsets.only(left: 46),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: ratio,
                    minHeight: 5,
                    backgroundColor: c.line2,
                    color: statusColor == c.muted ? c.muted : statusColor,
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Text(
                      '${_fmtSpeed(s.speedBps)}${eta != null && eta.isFinite ? ' · 预计 ${_fmtDuration(eta)}' : ''}',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                    const Spacer(),
                    if (_isRunning(s)) ...[
                      if (widget.manager.sessionPausable(s))
                        DownloadPauseButton(
                          session: s,
                          manager: widget.manager,
                          fontSize: 11,
                        ),
                      TextButton(
                        onPressed: () => widget.manager.cancelAll(s),
                        style: TextButton.styleFrom(
                          foregroundColor: c.red,
                          minimumSize: Size.zero,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('取消', style: TextStyle(fontSize: 11)),
                      ),
                    ],
                    if (s.retryAll != null && !_isRunning(s))
                      TextButton(
                        onPressed: () => widget.registry.retryAll(s),
                        style: TextButton.styleFrom(
                          minimumSize: Size.zero,
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text(
                          '全部重试',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          if (s.items.isNotEmpty) ...[
            const SizedBox(height: 6),
            Padding(
              padding: const EdgeInsets.only(left: 46),
              child: Column(
                children: [
                  Divider(height: 1, color: c.line2),
                  const SizedBox(height: 4),
                  for (final item in s.items) _itemRow(c, s, item),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _itemRow(McColors c, DownloadSession s, DownloadItem item) {
    final ratio = item.ratio;
    final itemColor = switch (item.status) {
      DownloadItemStatus.done => c.grass,
      DownloadItemStatus.failed => c.red,
      DownloadItemStatus.paused => c.gold,
      DownloadItemStatus.cancelled => c.muted,
      _ => c.diamond,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 140,
            child: Text(
              item.label,
              style: TextStyle(fontSize: 11, color: c.text2),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 5,
              backgroundColor: c.line2,
              color: itemColor,
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 44,
            child: Text(
              item.percent == null ? '—' : '${item.percent}%',
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 10, color: c.muted),
            ),
          ),
          if (item.pieces.length > 1) ...[
            const SizedBox(width: 6),
            _pieceDots(c, item),
          ],
          const SizedBox(width: 6),
          if (widget.manager.itemPausable(s, item) &&
              (item.status == DownloadItemStatus.running ||
                  item.status == DownloadItemStatus.queued ||
                  item.status == DownloadItemStatus.paused))
            IconButton(
              icon: Icon(
                item.status == DownloadItemStatus.paused
                    ? Icons.play_arrow_rounded
                    : Icons.pause_rounded,
                size: 15,
                color: c.text2,
              ),
              onPressed: () => widget.manager.togglePause(s, item),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              tooltip: item.status == DownloadItemStatus.paused ? '继续' : '暂停',
            ),
          if (item.status == DownloadItemStatus.failed && s.retryItem != null)
            IconButton(
              icon: Icon(Icons.replay_outlined, size: 15, color: c.red),
              onPressed: () => widget.registry.retryItem(s, item),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
              tooltip: '重试',
            ),
        ],
      ),
    );
  }

  Widget _pieceDots(McColors c, DownloadItem item) {
    final total = item.bytesTotal > 0 ? item.bytesTotal : 1;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final done in item.pieces)
          Container(
            width: 5,
            height: 12,
            margin: const EdgeInsets.only(right: 2),
            decoration: BoxDecoration(
              color: done >= total / item.pieces.length ? c.grass : c.line2,
              borderRadius: BorderRadius.circular(1),
            ),
          ),
      ],
    );
  }

  static String _fmtBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  static String _fmtSpeed(double bps) {
    if (bps <= 0) return '0 B/s';
    return '${_fmtBytes(bps.round())}/s';
  }

  static String _fmtDuration(double seconds) {
    if (seconds < 60) return '${seconds.round()} 秒';
    if (seconds < 3600) return '${(seconds / 60).round()} 分钟';
    return '${(seconds / 3600).toStringAsFixed(1)} 小时';
  }
}
