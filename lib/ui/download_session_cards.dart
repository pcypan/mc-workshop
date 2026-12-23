/// 内嵌式 PCL 风格下载进度卡片。
///
/// 监听 [DownloadRegistry]，把下载会话渲染成「一条总进度条 + 每个文件一条
/// 独立进度条」，与独立「下载管理」页同款，直接嵌在业务面板里：点一次即可
/// 就地看到逐文件进度，不必切页；同一批下载仍登记在下载管理页可回看。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../launcher/download_manager.dart';
import '../launcher/download_registry.dart';
import 'download_pause_button.dart';
import 'theme.dart';

/// 内嵌的多会话进度卡片列表。
class DownloadSessionCards extends StatefulWidget {
  final DownloadRegistry registry;
  final DownloadManager manager;

  /// 只显示 label 含此片段的会话；为空则全部显示。
  final String labelContains;

  /// 最多显示几个会话（最新在前）。
  final int limit;

  /// 内嵌进度卡默认只展示在途/失败会话；已完成的卡片留在「下载管理」页回看，
  /// 不在这里长期占位。需要展示历史时显式传 true。
  final bool showFinished;

  final String title;

  /// 折叠逐文件列表：只显示会话级进度条，文件名收进「展开 N 个文件」。
  /// 批量补下几十个 Mod 时逐文件各一条进度条会瞬间糊满一屏，业务面板
  /// 应当只保留会话级总进度，细节留给「下载管理」页或用户主动展开。
  final bool collapseItems;

  DownloadSessionCards({
    super.key,
    DownloadRegistry? registry,
    DownloadManager? manager,
    this.labelContains = '',
    this.limit = 3,
    this.showFinished = false,
    this.title = '下载进度',
    this.collapseItems = false,
  })  : registry = registry ?? DownloadRegistry.instance,
        manager = manager ?? DownloadManager.instance;

  @override
  State<DownloadSessionCards> createState() => _DownloadSessionCardsState();
}

class _DownloadSessionCardsState extends State<DownloadSessionCards> {
  /// 已展开逐文件列表的会话 id（只在 [DownloadSessionCards.collapseItems] 时生效）。
  final Set<String> _expanded = <String>{};

  /// 每秒刷新一次，让「静止 N 秒」这类等待提示自己走起来；
  /// 没有在途条目时不重建，避免空转。
  Timer? _ticker;

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.registry.addListener(_onChanged);
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      final hasRunning = widget.registry.sessions.any(
        (s) => s.items.any((i) => i.status == DownloadItemStatus.running),
      );
      if (hasRunning) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    widget.registry.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final all = widget.registry.sessions;
    final matched = all.where((s) {
      if (widget.labelContains.isNotEmpty &&
          !s.label.contains(widget.labelContains)) {
        return false;
      }
      if (widget.showFinished) return true;
      // 完成后立刻从业务面板消失；失败保留，避免用户漏看缺文件/异常。
      return s.status != DownloadSessionStatus.done &&
          s.status != DownloadSessionStatus.cancelled;
    }).toList();
    final sessions = matched.take(widget.limit).toList();
    if (sessions.isEmpty) return const SizedBox.shrink();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(Icons.downloading, size: 14, color: c.grass),
            const SizedBox(width: 6),
            Text(
              widget.title,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                color: c.text2,
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        for (final s in sessions) _card(c, s),
      ],
    );
  }

  bool _isRunning(DownloadSession s) =>
      s.status == DownloadSessionStatus.running ||
      s.status == DownloadSessionStatus.paused;

  /// 仅「安装型阶段会话」按步骤数显示：各阶段 total 都是 1（占位），
  /// 真实下载会话（如汉化的依赖补下）total 是字节/文件数，应保留速度显示。
  bool _isStaged(DownloadSession s) =>
      s.items.isNotEmpty &&
      s.items.every((e) => e.id.startsWith('stage:')) &&
      s.bytesTotal <= s.items.length;

  Widget _card(McColors c, DownloadSession s) {
    final ratio = s.ratio;
    final staged = _isStaged(s);
    final paused = widget.manager.isSessionPaused(s);
    final (statusLabel, statusColor) = paused
        ? ('已暂停', c.gold)
        : switch (s.status) {
            DownloadSessionStatus.running =>
              (staged ? '安装中' : '下载中', c.grass),
            DownloadSessionStatus.paused => ('已暂停', c.gold),
            DownloadSessionStatus.done => ('已完成', c.diamond),
            DownloadSessionStatus.failed => ('部分失败', c.red),
            DownloadSessionStatus.cancelled => ('已取消', c.muted),
          };
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.inventory_2_outlined, size: 13, color: c.diamond),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  s.label,
                  style: TextStyle(fontSize: 11.5, color: c.text),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(3),
                ),
                child: Text(statusLabel,
                    style: TextStyle(fontSize: 9.5, color: statusColor)),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Row(
            children: [
              Expanded(
                child: LinearProgressIndicator(
                  value: ratio,
                  minHeight: 6,
                  backgroundColor: c.line2,
                  color: c.grass,
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 66,
                child: Text(
                  ratio == null ? '—' : '${(ratio * 100).round()}%',
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 10.5, color: c.text2),
                ),
              ),
            ],
          ),
          const SizedBox(height: 5),
          Row(
            children: [
              Text(
                staged
                    ? '${s.doneFiles}/${s.totalFiles} 阶段'
                        '${s.failedFiles > 0 ? ' · ${s.failedFiles} 失败' : ''}'
                    : '${s.doneFiles}/${s.totalFiles} 文件'
                        '${s.failedFiles > 0 ? ' · ${s.failedFiles} 失败' : ''}'
                        ' · ${_fmtBytes(s.bytesDone)}/${_fmtBytes(s.bytesTotal)}'
                        ' · ${_fmtSpeed(s.speedBps)}',
                style: TextStyle(fontSize: 9.5, color: c.muted),
              ),
              const Spacer(),
              if (_isRunning(s) && widget.manager.sessionPausable(s))
                DownloadPauseButton(
                  session: s,
                  manager: widget.manager,
                  fontSize: 10,
                ),
              if (_isRunning(s))
                TextButton(
                  onPressed: () => widget.manager.cancelAll(s),
                  style: TextButton.styleFrom(
                    foregroundColor: c.red,
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('取消', style: TextStyle(fontSize: 10)),
                )
              else if (s.retryAll != null)
                TextButton(
                  onPressed: () => widget.registry.retryAll(s),
                  style: TextButton.styleFrom(
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: const Text('重试', style: TextStyle(fontSize: 10)),
                ),
            ],
          ),
          // 失败原因直接展示：只显示「部分失败」而不给原因，用户无法判断
          // 是镜像挂了、限流还是文件缺失，只能反复重试。
          if (s.error.trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              s.error.trim(),
              style: TextStyle(fontSize: 10, color: c.red, height: 1.3),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
            ),
          ],
          if (s.items.isNotEmpty) ...[
            const SizedBox(height: 3),
            Divider(height: 1, color: c.line2),
            if (widget.collapseItems && !_expanded.contains(s.id))
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                  onPressed: () => setState(() => _expanded.add(s.id)),
                  style: TextButton.styleFrom(
                    minimumSize: Size.zero,
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  child: Text(
                    '展开 ${s.items.length} 个文件详情',
                    style: TextStyle(fontSize: 10, color: c.muted),
                  ),
                ),
              )
            else ...[
              if (widget.collapseItems)
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setState(() => _expanded.remove(s.id)),
                    style: TextButton.styleFrom(
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(
                      '收起',
                      style: TextStyle(fontSize: 10, color: c.muted),
                    ),
                  ),
                ),
              for (final item in s.items) _itemRow(c, s, item),
            ],
          ],
        ],
      ),
    );
  }

  Widget _itemRow(McColors c, DownloadSession s, DownloadItem item) {
    final ratio = item.ratio;
    final color = switch (item.status) {
      DownloadItemStatus.done => c.grass,
      DownloadItemStatus.failed => c.red,
      DownloadItemStatus.paused => c.gold,
      DownloadItemStatus.cancelled => c.muted,
      _ => c.diamond,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 128,
            child: Text(
              item.label,
              style: TextStyle(fontSize: 10, color: c.text2),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 4,
              backgroundColor: c.line2,
              color: color,
            ),
          ),
          const SizedBox(width: 6),
          SizedBox(
            width: 36,
            child: Text(
              item.percent == null ? '—' : '${item.percent}%',
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 9.5, color: c.muted),
            ),
          ),
          const SizedBox(width: 4),
          // 等待提示：超过 5 秒没有字节推进就显示「静止 Ns」，
          // 让「换源/超时中」看得出来，而不是一条不动的进度条。
          SizedBox(
            width: 56,
            child: Text(
              _waitHint(item),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 9, color: c.muted),
            ),
          ),
          if (widget.manager.itemPausable(s, item) &&
              (item.status == DownloadItemStatus.running ||
                  item.status == DownloadItemStatus.queued ||
                  item.status == DownloadItemStatus.paused))
            Padding(
              padding: const EdgeInsets.only(left: 2),
              child: Tooltip(
                message: item.status == DownloadItemStatus.paused ? '继续' : '暂停',
                child: InkWell(
                  onTap: () => widget.manager.togglePause(s, item),
                  borderRadius: BorderRadius.circular(3),
                  child: Padding(
                    padding: const EdgeInsets.all(1),
                    child: Icon(
                      item.status == DownloadItemStatus.paused
                          ? Icons.play_arrow_rounded
                          : Icons.pause_rounded,
                      size: 14,
                      color: c.text2,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 行尾的等待/速度提示。
  String _waitHint(DownloadItem item) {
    if (item.status == DownloadItemStatus.running) {
      final at = item.updatedAt;
      if (at != null) {
        final idle = DateTime.now().difference(at).inSeconds;
        if (idle >= 5) return '静止 ${idle}s';
      }
      final bps = item.speedBps;
      if (bps > 0) {
        if (bps >= 1024 * 1024) {
          return '${(bps / (1024 * 1024)).toStringAsFixed(1)}M/s';
        }
        return '${(bps / 1024).round()}K/s';
      }
      return item.stage.isEmpty ? '' : item.stage;
    }
    if (item.status == DownloadItemStatus.failed && item.error.isNotEmpty) {
      final e = item.error;
      return e.length > 8 ? '${e.substring(0, 8)}…' : e;
    }
    return '';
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
}
