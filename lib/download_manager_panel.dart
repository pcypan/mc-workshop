/// 独立「下载管理」页：PCL 式总进度 / 速度 / 剩余文件 / 分块可视化 /
/// 暂停恢复 / 取消 / 单条重试。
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
import 'ui/widgets.dart';

class DownloadManagerPanel extends StatefulWidget {
  final DownloadRegistry registry;
  final DownloadManager manager;
  final void Function(String msg)? onLog;

  DownloadManagerPanel({
    super.key,
    DownloadRegistry? registry,
    DownloadManager? manager,
    this.onLog,
  })  : registry = registry ?? DownloadRegistry.instance,
        // 必须用与业务下载方同一个 manager：_gates 存在 manager 实例上，
        // 另 new 一个会让「暂停」只改 UI 状态、底层下载仍在继续。
        manager = manager ?? (registry == null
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

    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _summary(c, sessions.length, active.length, totalSpeed, remaining),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
            child: Row(
              children: [
                Icon(Icons.download_outlined, size: 16, color: c.grass),
                const SizedBox(width: 8),
                Text('下载任务',
                    style: TextStyle(fontSize: 14, color: c.text, fontWeight: FontWeight.w600)),
                const Spacer(),
                TextButton.icon(
                  onPressed: sessions.any((e) => !_isRunning(e))
                      ? () => widget.registry.clearFinished()
                      : null,
                  icon: const Icon(Icons.cleaning_services_outlined, size: 14),
                  label: const Text('清除已完成', style: TextStyle(fontSize: 11)),
                ),
              ],
            ),
          ),
          Expanded(
            child: sessions.isEmpty
                ? McEmpty(
                    '还没有下载任务\n在游戏中心「补全文件」或安装原版后，\n进度会显示在这里',
                    icon: Icons.cloud_download_outlined,
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
                    itemCount: sessions.length,
                    itemBuilder: (ctx, i) =>
                        _sessionCard(c, sessions[i]),
                  ),
          ),
        ],
      ),
    );
  }

  bool _isRunning(DownloadSession s) =>
      s.status == DownloadSessionStatus.running ||
      s.status == DownloadSessionStatus.paused;

  Widget _summary(McColors c, int total, int active, double speed, int remaining) {
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.line),
      ),
      child: Row(
        children: [
          _metric(c, '进行中', '$active', Icons.sync_outlined),
          _metric(c, '剩余文件', '$remaining', Icons.insert_drive_file_outlined),
          _metric(c, '总速度', _fmtSpeed(speed), Icons.speed_outlined),
          _metric(c, '历史任务', '$total', Icons.history_outlined),
        ],
      ),
    );
  }

  Widget _metric(McColors c, String label, String value, IconData icon) =>
      Expanded(
        child: Row(
          children: [
            Icon(icon, size: 18, color: c.diamond),
            const SizedBox(width: 8),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(value,
                    style: TextStyle(fontSize: 16, color: c.text, fontWeight: FontWeight.w600)),
                Text(label, style: TextStyle(fontSize: 10.5, color: c.muted)),
              ],
            ),
          ],
        ),
      );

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
            DownloadSessionStatus.done => c.diamond,
            DownloadSessionStatus.failed => c.red,
            DownloadSessionStatus.cancelled => c.muted,
          };
    final eta = s.etaSeconds;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.folder_zip_outlined, size: 15, color: c.diamond),
              const SizedBox(width: 8),
              Expanded(
                child: Text(s.label,
                    style: TextStyle(fontSize: 12.5, color: c.text),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(statusLabel,
                    style: TextStyle(fontSize: 10, color: statusColor)),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 7,
                  backgroundColor: c.line2,
                  color: c.grass,
                ),
              ),
              const SizedBox(width: 10),
              SizedBox(
                width: 84,
                child: Text(
                  ratio == null ? '—' : '${(ratio * 100).round()}%',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 11, color: c.text2),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(
                staged
                    ? '${s.doneFiles}/${s.totalFiles} 阶段'
                        '${s.failedFiles > 0 ? ' · ${s.failedFiles} 失败' : ''}'
                    : '${s.doneFiles}/${s.totalFiles} 文件'
                        '${s.failedFiles > 0 ? ' · ${s.failedFiles} 失败' : ''}'
                        ' · ${_fmtBytes(s.bytesDone)} / ${_fmtBytes(s.bytesTotal)}'
                        ' · ${_fmtSpeed(s.speedBps)}',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
              const Spacer(),
              if (eta != null && eta.isFinite)
                Text('预计 ${_fmtDuration(eta)}',
                    style: TextStyle(fontSize: 10.5, color: c.muted)),
              if (_isRunning(s)) ...[
                const SizedBox(width: 8),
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
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  child: const Text('取消', style: TextStyle(fontSize: 11)),
                ),
              ],
              if (s.retryAll != null && !_isRunning(s))
                TextButton(
                  onPressed: () => widget.registry.retryAll(s),
                  style: TextButton.styleFrom(
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap),
                  child: const Text('全部重试', style: TextStyle(fontSize: 11)),
                ),
            ],
          ),
          if (s.items.isNotEmpty) ...[
            const SizedBox(height: 6),
            Divider(height: 1, color: c.line2),
            const SizedBox(height: 4),
            for (final item in s.items) _itemRow(c, s, item),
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
            width: 150,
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
            width: 48,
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
              color: done >= total / item.pieces.length
                  ? c.grass
                  : c.line2,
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
