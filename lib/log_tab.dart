import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'ui/theme.dart';
import 'ui/widgets.dart';

/// 日志级别筛选：all=全部 / warn=警告与错误 / info=普通信息。
enum LogLevelFilter { all, warn, info }

/// 日志 tab：运行日志与提示，可搜索 / 按级别过滤 / 复制 / 导出。
class LogTab extends StatefulWidget {
  final String log;
  final List<String> issues;

  const LogTab({super.key, required this.log, required this.issues});

  @override
  State<LogTab> createState() => _LogTabState();
}

class _LogTabState extends State<LogTab> {
  final TextEditingController _searchCtl = TextEditingController();
  String _query = '';
  LogLevelFilter _level = LogLevelFilter.all;

  @override
  void dispose() {
    _searchCtl.dispose();
    super.dispose();
  }

  /// 日志行是否属于「警告/错误」：沿用主页面 _warnMsg 的 ⚠ 前缀，
  /// 另兼容常见的 error/fail/异常 关键词，避免漏掉历史日志。
  static bool _isWarn(String line) {
    final l = line.toLowerCase();
    return line.contains('⚠') ||
        l.contains('error') ||
        l.contains('fail') ||
        line.contains('错误') ||
        line.contains('失败') ||
        line.contains('异常');
  }

  /// 把整份日志切行（去空行、去行尾空白）。只在 build 里做一次，供过滤与
  /// 计数共用——旧实现在同一次 build 里 split 了三遍，日志上千行时纯属白费。
  static List<String> _splitLines(String log) => log
      .split('\n')
      .map((l) => l.trimRight())
      .where((l) => l.trim().isNotEmpty)
      .toList(growable: false);

  List<String> _filteredLog([List<String>? pre]) {
    final q = _query.trim().toLowerCase();
    return (pre ?? _splitLines(widget.log)).where((l) {
      if (_level == LogLevelFilter.warn && !_isWarn(l)) return false;
      if (_level == LogLevelFilter.info && _isWarn(l)) return false;
      if (q.isNotEmpty && !l.toLowerCase().contains(q)) return false;
      return true;
    }).toList(growable: false);
  }

  List<String> _filteredIssues() {
    final q = _query.trim().toLowerCase();
    return widget.issues
        .where((s) => q.isEmpty || s.toLowerCase().contains(q))
        .toList(growable: false);
  }

  void _clearFilters() {
    _searchCtl.clear();
    setState(() {
      _query = '';
      _level = LogLevelFilter.all;
    });
  }

  Future<void> _copyAll() async {
    final text = _filteredLog().join('\n');
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('日志已复制到剪贴板')),
      );
    }
  }

  Future<void> _exportTxt() async {
    final text = _filteredLog().join('\n');
    if (text.isEmpty) return;
    try {
      final dest = await FilePicker.platform.saveFile(
        dialogTitle: '导出运行日志',
        fileName: 'MC汉化启动器_运行日志.txt',
      );
      if (dest == null) return;
      final f = File(dest);
      await f.writeAsString(text);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('日志已导出：$dest')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('导出失败：$e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final lines = _splitLines(widget.log);
    final filtered = _filteredLog(lines);
    final issues = _filteredIssues();
    final lineCount = lines.length;
    final isFiltered = _query.isNotEmpty || _level != LogLevelFilter.all;

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 搜索与级别过滤条。
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const Key('log_search'),
                  controller: _searchCtl,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: '搜索日志与提示（关键词）',
                    prefixIcon: const Icon(Icons.search, size: 16),
                    isDense: true,
                    border: const OutlineInputBorder(),
                    suffixIcon: _query.isEmpty
                        ? null
                        : IconButton(
                            icon: const Icon(Icons.clear, size: 15),
                            onPressed: _clearFilters,
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              DropdownButton<LogLevelFilter>(
                key: const Key('log_level_filter'),
                value: _level,
                onChanged: (v) {
                  if (v != null) setState(() => _level = v);
                },
                items: const [
                  DropdownMenuItem(
                    value: LogLevelFilter.all,
                    child: Text('全部'),
                  ),
                  DropdownMenuItem(
                    value: LogLevelFilter.warn,
                    child: Text('警告/错误'),
                  ),
                  DropdownMenuItem(
                    value: LogLevelFilter.info,
                    child: Text('普通信息'),
                  ),
                ],
              ),
              const SizedBox(width: 8),
              IconButton(
                key: const Key('log_copy'),
                tooltip: '复制当前筛选结果',
                icon: const Icon(Icons.copy_all_outlined, size: 18),
                onPressed: filtered.isEmpty ? null : _copyAll,
              ),
              IconButton(
                key: const Key('log_export'),
                tooltip: '导出当前筛选结果为 txt',
                icon: const Icon(Icons.file_download_outlined, size: 18),
                onPressed: filtered.isEmpty ? null : _exportTxt,
              ),
            ],
          ),
          const SizedBox(height: 12),
          McPanel(
            title: '运行提示',
            note: isFiltered
                ? '${issues.length} / ${widget.issues.length} 条'
                : '${issues.length} 条',
            icon: Icons.warning_amber_outlined,
            padding: const EdgeInsets.all(12),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 150),
              child: issues.isEmpty
                  ? Text(
                      isFiltered ? '（没有匹配的提示）' : '（暂无提示）',
                      style: TextStyle(fontSize: 11.5, color: c.muted),
                    )
                  : ListView.separated(
                      shrinkWrap: true,
                      itemCount: issues.length,
                      separatorBuilder: (_, _) => const SizedBox(height: 8),
                      itemBuilder: (_, i) => McNote(issues[i]),
                    ),
            ),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: McPanel(
              title: '运行日志',
              note: isFiltered
                  ? '${filtered.length} / $lineCount 行'
                  : '最近 ${lineCount > 120 ? 120 : lineCount} 行',
              icon: Icons.terminal,
              fill: true,
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
              child: filtered.isEmpty
                  ? Align(
                      alignment: Alignment.topLeft,
                      child: Text(
                        isFiltered ? '（没有匹配的日志）' : '（暂无日志）',
                        style: TextStyle(fontSize: 11.5, color: c.muted),
                      ),
                    )
                  : SelectionArea(
                      child: McLogLines(
                        filtered.take(120).join('\n'),
                        expand: true,
                        maxLines: 120,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 14),
          McStatusBar(
            items: [
              const McT('运行日志 '),
              McT('$lineCount', bold: true),
              const McT(' 行 · 运行提示 '),
              McT('${widget.issues.length}', bold: true),
              const McT(' 条'),
              const McT('|'),
              if (isFiltered)
                McT('已筛选 ${filtered.length} 行', bold: true)
              else
                const McT('出错时先看这里'),
            ],
          ),
        ],
      ),
    );
  }
}
