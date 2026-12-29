// ignore_for_file: invalid_use_of_protected_member
part of 'batch_tab.dart';

extension _BatchUiRow on BatchTabState {
  Widget _row(BuildContext context, McColors c, _JarItem it) {
    final tone = switch (it.status) {
      '完成' => McTone.ok,
      '失败' => McTone.err,
      '处理中' => McTone.run,
      _ => McTone.neutral,
    };
    final name = it.path.split(Platform.pathSeparator).last;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: c.line2)),
      ),
      child: Row(
        children: [
          Expanded(
            flex: 5,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12.5, color: c.text),
                ),
                if (it.detail.isNotEmpty)
                  Text(
                    it.detail,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              _fmtSize(it.sizeBytes),
              style: TextStyle(fontSize: 12, color: c.text2),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              it.total > 0 ? '${it.total}' : '—',
              style: McColors.mono.copyWith(fontSize: 11.5, color: c.text2),
            ),
          ),
          Expanded(flex: 2, child: McPill(it.status, tone: tone)),
          Expanded(
            flex: 3,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (it.status == '完成')
                  IconButton(
                    icon: const Icon(Icons.restore, size: 18),
                    tooltip: '还原备份',
                    onPressed: () {
                      try {
                        final (ok, msg) = restoreBackup(it.path);
                        setState(() => it.detail = ok ? '已还原备份' : msg);
                        widget.onLog(msg);
                      } catch (e) {
                        widget.onWarn('还原失败：$e');
                      }
                    },
                  ),
                if (it.status == '完成' && it.untranslated.isNotEmpty)
                  IconButton(
                    icon: const Icon(Icons.translate, size: 18),
                    tooltip: '未翻译键报告',
                    onPressed: () {
                      showUntranslatedReportDialog(
                        context,
                        title: name,
                        entries: it.untranslated,
                        jarName: name,
                      );
                    },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 存在可还原备份（.disabled / .disabled.N / .backup）的条目数（按路径去重）。
  int get _restorableCount =>
      _items.map((e) => e.path).toSet().where(hasBackup).length;
}
