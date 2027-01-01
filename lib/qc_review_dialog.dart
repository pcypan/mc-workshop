/// 汉化质检校对对话框。
///
/// 汇总所有已翻译 Mod 的质检问题（译文=原文 / 半翻残留 / 占位符缺失 /
/// 译文偏长等），支持逐条修改译文并即时复检，可导出 HTML 对照报告。
/// 修改通过 onConfirm 回传给调用方写回 WorkshopEntry。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:file_picker/file_picker.dart';

import 'core/quality.dart';
import 'core/workshop_localizer.dart';
import 'ui/theme.dart';

/// 一条可编辑的质检问题（带所属 Mod 路径）。
class _Row {
  final String modName;

  /// 条目唯一键（[WorkshopEntry.key]）：同一 JAR 的多个语言目标互不冲突。
  final String modKey;
  final QcIssue issue;
  final TextEditingController ctl;
  _Row(this.modName, this.modKey, this.issue, this.ctl);
}

class QcReviewDialog extends StatefulWidget {
  /// 参与校对的条目（一般传入所有已翻译的 WorkshopEntry）。
  final List<WorkshopEntry> entries;

  /// 用户点「保存修改」后回调：[WorkshopEntry.key] -> {语言键: 新译文}。
  final void Function(Map<String, Map<String, String>> changes) onConfirm;

  const QcReviewDialog({
    super.key,
    required this.entries,
    required this.onConfirm,
  });

  @override
  State<QcReviewDialog> createState() => _QcReviewDialogState();
}

class _QcReviewDialogState extends State<QcReviewDialog> {
  final List<_Row> _rows = [];
  String _filter = 'actionable'; // actionable / all
  String? _modFilter;

  @override
  void initState() {
    super.initState();
    for (final e in widget.entries) {
      final qc = e.qc;
      if (qc == null) continue;
      for (final issue in qc.issues) {
        // 所有问题都保留在 _rows，由 _visible 按筛选器决定展示，
        // 这样切到「全部」才能看到 info 级问题。
        _rows.add(_Row(
          e.displayName,
          e.key,
          issue,
          TextEditingController(text: issue.zh),
        ));
      }
    }
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.ctl.dispose();
    }
    super.dispose();
  }

  List<String> get _modNames {
    final names = <String>{};
    for (final r in _rows) {
      names.add(r.modName);
    }
    final list = names.toList()..sort();
    return list;
  }

  List<_Row> get _visible {
    return _rows.where((r) {
      if (_modFilter != null && r.modName != _modFilter) return false;
      if (_filter == 'actionable' && r.issue.severity == 'info') return false;
      return true;
    }).toList();
  }

  int get _errorCount =>
      _rows.where((r) => r.issue.severity == 'error').length;
  int get _warnCount => _rows.where((r) => r.issue.severity == 'warn').length;

  Future<void> _exportReport() async {
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出汉化质检报告',
      fileName: '汉化质检报告.html',
      allowedExtensions: const ['html'],
    );
    if (out == null || !mounted) return;
    final path = out.toLowerCase().endsWith('.html') ? out : '$out.html';
    try {
      final buf = StringBuffer();
      for (final e in widget.entries) {
        if (e.prep == null || e.qc == null) continue;
        buf.writeln(
          buildReportHtml(
            e.displayName,
            e.prep!.baseFlat,
            e.translations,
            qc: e.qc,
          ),
        );
      }
      if (buf.isEmpty) {
        widget.onConfirm(const {});
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('没有可导出的质检结果')),
        );
        return;
      }
      File(path).writeAsStringSync(buf.toString());
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('质检报告已导出：$path')),
        );
      }
    } catch (err) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导出失败：$err')),
        );
      }
    }
  }

  void _save() {
    // 总是逐条对比当前输入框与原始译文，不依赖 _changed 标志，
    // 避免用户改了却因没有触发 onChanged（如粘贴/自动填充）而丢失修改。
    final changes = <String, Map<String, String>>{};
    for (final r in _rows) {
      final nv = r.ctl.text.trim();
      if (nv == r.issue.zh) continue;
      final byKey = changes.putIfAbsent(r.modKey, () => {});
      byKey[r.issue.key] = nv;
    }
    widget.onConfirm(changes);
    Navigator.pop(context);
  }

  Color _sevColor(McColors c, String sev) => switch (sev) {
        'error' => c.red,
        'warn' => c.gold,
        _ => c.diamond,
      };

  String _typeLabel(String type) => switch (type) {
        'empty' => '译文为空',
        'placeholder_missing' => '占位符缺失',
        'mixed_language' => '疑似半翻',
        'untranslated' => '疑似未翻译',
        'no_cjk' => '无中文',
        'too_long' => '译文偏长',
        _ => type,
      };

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final showFilters = _rows.isNotEmpty;
    return AlertDialog(
      title: Row(
        children: [
          const Icon(Icons.fact_check_outlined, size: 20),
          const SizedBox(width: 8),
          const Expanded(child: Text('质检校对')),
          if (_rows.isEmpty)
            const Text('')
          else
            Text('$_errorCount 错误 · $_warnCount 警告',
                style: TextStyle(fontSize: 12, color: McColors.of(context).muted)),
        ],
      ),
      content: SizedBox(
        width: 860,
        height: 520,
        child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (showFilters) Row(
                    children: [
                      SizedBox(
                        width: 220,
                        child: DropdownButtonFormField<String?>(
                          isExpanded: true,
                          initialValue: _modFilter,
                          decoration: const InputDecoration(
                            isDense: true,
                            labelText: '按 Mod 筛选',
                            border: OutlineInputBorder(),
                          ),
                          items: [
                            const DropdownMenuItem<String?>(
                              value: null,
                              child: Text('全部 Mod'),
                            ),
                            ..._modNames.map(
                              (n) => DropdownMenuItem<String?>(
                                value: n,
                                child: Text(n, overflow: TextOverflow.ellipsis),
                              ),
                            ),
                          ],
                          onChanged: (v) => setState(() => _modFilter = v),
                        ),
                      ),
                      const SizedBox(width: 12),
                      SegmentedButton<String>(
                        segments: const [
                          ButtonSegment(
                            value: 'actionable',
                            label: Text('待处理'),
                          ),
                          ButtonSegment(value: 'all', label: Text('全部')),
                        ],
                        selected: {_filter},
                        onSelectionChanged: (s) =>
                            setState(() => _filter = s.first),
                      ),
                      const Spacer(),
                      Text('共 ${visible.length} 项',
                          style: TextStyle(
                              fontSize: 12, color: McColors.of(context).muted)),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Expanded(
                    child: visible.isEmpty
                        ? Center(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(Icons.verified_outlined,
                                    size: 44, color: Colors.green),
                                const SizedBox(height: 10),
                                Text(
                                  _rows.isEmpty
                                      ? '没有需要校对的质检问题'
                                      : '当前筛选下没有条目，可切到「全部」查看',
                                  style: const TextStyle(fontSize: 14),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  '先扫描并翻译 Mod，再来做质量检查',
                                  style: TextStyle(
                                      fontSize: 12, color: McColors.of(context).muted),
                                ),
                              ],
                            ),
                          )
                        : ListView.separated(
                            itemCount: visible.length,
                            separatorBuilder: (context, _) =>
                                const Divider(height: 1),
                            itemBuilder: (context, i) => _issueRow(visible[i], McColors.of(context)),
                          ),
                  ),
                ],
              ),
      ),
      actions: [
        TextButton.icon(
          onPressed: _rows.isEmpty ? null : _exportReport,
          icon: const Icon(Icons.description_outlined, size: 16),
          label: const Text('导出 HTML 报告'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: _rows.isEmpty ? null : _save,
          child: const Text('保存修改'),
        ),
      ],
    );
  }

  Widget _issueRow(_Row r, McColors c) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: _sevColor(c, r.issue.severity).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(4),
                ),
                child: Text(
                  r.issue.severity == 'error' ? '错误' : (r.issue.severity == 'warn' ? '警告' : '提示'),
                  style: TextStyle(
                      fontSize: 11, color: _sevColor(c, r.issue.severity)),
                ),
              ),
              const SizedBox(width: 6),
              Text(_typeLabel(r.issue.type),
                  style: TextStyle(fontSize: 11, color: McColors.of(context).muted)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${r.modName} · ${r.issue.key}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            r.issue.detail,
            style: TextStyle(fontSize: 11, color: McColors.of(context).muted),
          ),
          const SizedBox(height: 4),
          Text('原文：${r.issue.en}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11.5)),
          const SizedBox(height: 6),
          TextField(
            controller: r.ctl,
            decoration: const InputDecoration(
              isDense: true,
              labelText: '译文（可直接修改）',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
    );
  }
}
