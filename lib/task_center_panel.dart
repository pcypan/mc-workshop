/// 全局任务中心面板：集中查看正在运行的长任务并逐个/批量取消。
///
/// 挂在标题栏的任务按钮上，以 overlay 形式弹出；数据来自 [TaskRegistry]。
/// Esc 的全局取消入口在 main.dart（调 TaskRegistry.cancelAll）。
library;

import 'package:material_ui/material_ui.dart';

import 'core/task_registry.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

const double _kPopupWidth = 340;
const double _kPopupHeight = 460;

/// 任务中心按钮：显示活跃任务数徽标，点击弹出面板。
class TaskCenterButton extends StatefulWidget {
  const TaskCenterButton({
    super.key,
    required this.registry,
    this.foregroundColor,
    this.badgeBackgroundColor,
    this.badgeForegroundColor,
    this.compact = false,
  });

  final TaskRegistry registry;
  final Color? foregroundColor;
  final Color? badgeBackgroundColor;
  final Color? badgeForegroundColor;
  final bool compact;

  @override
  State<TaskCenterButton> createState() => _TaskCenterButtonState();
}

class _TaskCenterButtonState extends State<TaskCenterButton> {
  final _overlayKey = GlobalKey();

  void _onRegistryChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    widget.registry.addListener(_onRegistryChanged);
  }

  @override
  void dispose() {
    widget.registry.removeListener(_onRegistryChanged);
    super.dispose();
  }

  void _showPanel() {
    final box = _overlayKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) return;
    final c = McColors.of(context);
    final pos = box.localToGlobal(Offset.zero);
    // 贴边保护：按钮靠近屏幕右侧/底部时把弹窗拉回可视区，
    // 避免任务进度被裁掉。弹窗最大尺寸与 _TaskCenterPopup 保持一致。
    final screen = MediaQuery.of(context).size;
    final maxLeft = screen.width - _kPopupWidth - 8;
    final maxTop = screen.height - _kPopupHeight - 8;
    final left = maxLeft > 8
        ? (pos.dx - 250).clamp(8.0, maxLeft).toDouble()
        : 8.0;
    final top = maxTop > 8 ? (pos.dy + 32).clamp(8.0, maxTop).toDouble() : 8.0;
    final overlay = Overlay.of(context);
    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => Stack(
        children: [
          // 点击面板外区域关闭。
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: () => entry.remove(),
            ),
          ),
          Positioned(
            left: left,
            top: top,
            child: _TaskCenterPopup(
              registry: widget.registry,
              onClose: () => entry.remove(),
              color: c,
            ),
          ),
        ],
      ),
    );
    overlay.insert(entry);
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final count = widget.registry.activeCount;
    final foreground = widget.foregroundColor ?? c.text2;
    final badgeBackground = widget.badgeBackgroundColor ?? c.diamond;
    final badgeForeground = widget.badgeForegroundColor ?? c.page;
    return InkWell(
      key: _overlayKey,
      borderRadius: BorderRadius.circular(6),
      onTap: _showPanel,
      child: Container(
        height: 28,
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          children: [
            Stack(
              clipBehavior: Clip.none,
              children: [
                Icon(
                  Icons.task_alt_outlined,
                  size: 15,
                  color: widget.foregroundColor ?? (count > 0 ? c.diamond : c.text2),
                ),
                if (count > 0)
                  Positioned(
                    right: -7,
                    top: -6,
                    child: Container(
                      constraints: const BoxConstraints(minWidth: 14),
                      height: 14,
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      decoration: BoxDecoration(
                        color: badgeBackground,
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Center(
                        child: Text(
                          '$count',
                          style: TextStyle(
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                            color: badgeForeground,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (!widget.compact) ...[
              const SizedBox(width: 6),
              Text('任务', style: TextStyle(fontSize: 12, color: foreground)),
            ],
          ],
        ),
      ),
    );
  }
}

class _TaskCenterPopup extends StatelessWidget {
  const _TaskCenterPopup({
    required this.registry,
    required this.onClose,
    required this.color,
  });

  final TaskRegistry registry;
  final VoidCallback onClose;
  final McColors color;

  @override
  Widget build(BuildContext context) {
    final c = color;
    final active = registry.active;
    final history = registry.history;
    return Container(
      width: _kPopupWidth,
      constraints: const BoxConstraints(maxHeight: _kPopupHeight),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(McShapeTheme.of(context)),
        border: Border.all(color: c.line),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 标题栏：任务数 + 全部取消 + 关闭。
          Container(
            padding: const EdgeInsets.fromLTRB(14, 11, 10, 11),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.line)),
            ),
            child: Row(
              children: [
                Icon(Icons.task_alt_outlined, size: 16, color: c.diamond),
                const SizedBox(width: 8),
                Text(
                  '任务中心',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
                const SizedBox(width: 6),
                if (active.isNotEmpty)
                  McPill('${active.length} 进行中', tone: McTone.run),
                const Spacer(),
                if (active.isNotEmpty)
                  TextButton(
                    onPressed: () => registry.cancelAll(),
                    style: TextButton.styleFrom(
                      foregroundColor: c.red,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text(
                      '全部取消 (Esc)',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                IconButton(
                  icon: Icon(Icons.close, size: 16, color: c.muted),
                  onPressed: onClose,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                ),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (active.isEmpty && history.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 24),
                      child: Center(
                        child: Column(
                          children: [
                            Icon(
                              Icons.check_circle_outline,
                              size: 28,
                              color: c.muted,
                            ),
                            const SizedBox(height: 8),
                            Text(
                              '当前没有任务',
                              style: TextStyle(fontSize: 12, color: c.muted),
                            ),
                          ],
                        ),
                      ),
                    ),
                  for (final e in active) _taskTile(c, e, active: true),
                  if (active.isNotEmpty && history.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Divider(height: 1, color: c.line2),
                    ),
                  if (history.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Text(
                        '最近完成',
                        style: TextStyle(
                          fontSize: 11,
                          color: c.muted,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  for (final e in history.take(6))
                    _taskTile(c, e, active: false),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _taskTile(McColors c, TaskEntry e, {required bool active}) {
    final percent = e.percent;
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
      decoration: BoxDecoration(
        color: c.card2.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: c.line2),
      ),
      child: Row(
        children: [
          Icon(
            switch (e.status) {
              TaskStatus.running => Icons.hourglass_top,
              TaskStatus.done => Icons.check_circle_outline,
              TaskStatus.cancelled => Icons.cancel_outlined,
              TaskStatus.error => Icons.error_outline,
            },
            size: 15,
            color: switch (e.status) {
              TaskStatus.running => c.diamond,
              TaskStatus.done => c.grass,
              TaskStatus.cancelled => c.muted,
              TaskStatus.error => c.red,
            },
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.label,
                  style: TextStyle(
                    fontSize: 12,
                    color: active ? c.text : c.text2,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
                if (active && percent != null) ...[
                  const SizedBox(height: 5),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: e.progress!.clamp(0.0, 1.0),
                      minHeight: 3,
                      backgroundColor: c.line,
                      color: c.diamond,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    '$percent%',
                    style: TextStyle(fontSize: 9.5, color: c.muted),
                  ),
                ] else if (active)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      '处理中…',
                      style: TextStyle(fontSize: 10, color: c.muted),
                    ),
                  ),
              ],
            ),
          ),
          if (active && e.cancel != null)
            InkWell(
              onTap: () => registry.cancelOne(e.id),
              borderRadius: BorderRadius.circular(5),
              child: Padding(
                padding: const EdgeInsets.all(5),
                child: Icon(Icons.stop_circle_outlined, size: 15, color: c.red),
              ),
            ),
        ],
      ),
    );
  }
}
