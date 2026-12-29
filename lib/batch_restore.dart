// ignore_for_file: invalid_use_of_protected_member
part of 'batch_tab.dart';

extension _BatchRestore on BatchTabState {
  /// 一次确认后把整批 jar 的原版备份覆盖回原文件。
  /// 还原是移动语义（备份被消耗），因此还原前留字节快照供 6 秒内一键撤销。
  Future<void> _restoreAll() async {
    if (_running || _items.isEmpty) return;
    final paths = <String>{for (final it in _items) it.path}.toList();
    final restorable = paths.where(hasBackup).length;
    if (restorable == 0) return;
    final messenger = ScaffoldMessenger.of(context); // await 前捕获
    final confirmed = await showRestoreBatchDialog(
      context,
      restorableCount: restorable,
      noBackupCount: paths.length - restorable,
    );
    if (confirmed != true || !mounted) return; // 用户取消或页面已卸载

    // 还原前为每个可还原 jar 留快照：实际备份路径 + 汉化版字节。
    // 只保留到 SnackBar 过期（6 秒），过期即可释放，避免长期占用内存。
    final undoSnapshots = <String, UndoRestoreEntry>{};
    for (final p in paths) {
      final candidates = backupCandidates(p);
      if (candidates.isEmpty) continue;
      try {
        undoSnapshots[p] = UndoRestoreEntry(
          candidates.first,
          File(p).readAsBytesSync(),
        );
      } catch (_) {}
    }

    final result = restoreBackupBatch(paths);
    final byPath = <String, BackupRestoreItem>{
      for (final e in result.items) e.jarPath: e,
    };
    setState(() {
      for (final it in _items) {
        final e = byPath[it.path];
        if (e == null) continue;
        it.detail = e.skipped ? '无备份，已跳过' : (e.ok ? '已还原备份' : e.msg);
      }
    });
    widget.onLog(
      '批量还原备份：共 ${result.total} 个，还原 ${result.restored} 个，'
      '跳过 ${result.skipped} 个，失败 ${result.failed} 个',
    );
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          '批量还原完成：${result.restored} 个已还原'
          '${result.skipped > 0 ? '，${result.skipped} 个无备份跳过' : ''}'
          '${result.failed > 0 ? '，${result.failed} 个失败（见日志）' : ''}',
        ),
        duration: const Duration(seconds: 6),
        action: undoSnapshots.isEmpty
            ? null
            : SnackBarAction(
                label: '撤销',
                onPressed: () {
                  final undoErrors = <String>[];
                  final undone = undoRestoreBatch(
                    undoSnapshots,
                    errors: undoErrors,
                  );
                  widget.onLog(
                    '已撤销批量还原：$undone 个恢复为汉化版'
                    '${undoErrors.isEmpty ? '' : '，失败 ${undoErrors.length} 个'}',
                  );
                  for (final err in undoErrors) {
                    widget.onWarn('撤销还原失败 $err');
                  }
                  // 刷新列表：撤销后备份复原，详情回到「可还原」状态提示。
                  if (mounted) {
                    setState(() {
                      for (final it in _items) {
                        if (undoSnapshots.containsKey(it.path)) {
                          it.detail = '已撤销还原，备份保留';
                        }
                      }
                    });
                  }
                },
              ),
      ),
    );
    for (final e in result.items.where((e) => !e.ok)) {
      widget.onWarn(
        '批量还原失败 ${e.jarPath.split(Platform.pathSeparator).last}：${e.msg}',
      );
    }
  }
}
