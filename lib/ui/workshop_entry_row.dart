/// 汉化工坊条目行：从 workshop_tab.dart 提取的纯展示组件。
///
/// 唯一写操作（勾选）通过 [onToggleSelected] 交回父 State 的 setState，
/// 此处只负责渲染，行为与原内联版本一致。
library;

import 'package:material_ui/material_ui.dart';

import '../core/workshop_localizer.dart'
    show WorkshopEntry, WorkshopEntryStatus;
import 'theme.dart' show McColors;
import 'widgets.dart' show McPill, McTone;

class WorkshopEntryRow extends StatelessWidget {
  const WorkshopEntryRow({
    super.key,
    required this.c,
    required this.entry,
    required this.running,
    required this.onToggleSelected,
  });

  final McColors c;
  final WorkshopEntry entry;
  final bool running;
  final void Function(bool? value) onToggleSelected;

  @override
  Widget build(BuildContext context) {
    final tone = switch (entry.status) {
      WorkshopEntryStatus.scanned => McTone.neutral,
      WorkshopEntryStatus.running => McTone.run,
      WorkshopEntryStatus.done => McTone.ok,
      WorkshopEntryStatus.failed => McTone.err,
    };
    final pct = (entry.coverage * 100).round();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 24,
            child: Checkbox(
              value: entry.selected,
              onChanged: running ? null : onToggleSelected,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  entry.displayName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5),
                ),
                const SizedBox(height: 2),
                Text(
                  entry.failedKeys.isNotEmpty
                      ? '失败 ${entry.failedKeys.length} 条可重试 · ${entry.detail}'
                      : (entry.qcActionable > 0
                          ? '质检待处理 ${entry.qcActionable} 项 · ${entry.detail}'
                          : (entry.warnings.isNotEmpty
                              ? entry.warnings.first
                              : entry.detail)),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 11,
                    color: (entry.failedKeys.isNotEmpty ||
                            entry.qcActionable > 0 ||
                            entry.warnings.isNotEmpty)
                        ? c.gold
                        : c.muted,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(
            width: 82,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '$pct% · ${entry.coveredKeys}/${entry.totalKeys}',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  value: entry.coverage,
                  minHeight: 4,
                  backgroundColor: c.line2,
                  color: c.grass,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(width: 76, child: McPill(entry.statusText, tone: tone)),
        ],
      ),
    );
  }
}
