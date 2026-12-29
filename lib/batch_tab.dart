import 'dart:async';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/async_env.dart';
import '../core/backend_factory.dart';
import '../core/batch_localizer.dart';
import '../core/jar_collect.dart';
import '../core/jar_utils.dart';
import '../core/localizer.dart';
import '../core/long_tail_jar.dart';
import '../core/mod_identity_service.dart'
    show captureModIdentitiesBeforeTranslation;
import '../core/mod_names.dart' show kModsNameFileName;
import '../core/openai_translate.dart';
import '../core/pause_gate.dart';
import '../core/resource_pack_export.dart';
import '../core/stats/stats.dart';
import '../core/task_registry.dart';
import '../core/diagnostics/translate_diagnostics.dart';
import '../core/workshop_localizer.dart' show workshopPackFormatForVersion;
import '../main.dart';
import 'restore_batch_dialog.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';
import 'untranslated_report_dialog.dart';

part 'batch_ui_row.dart';
part 'batch_restore.dart';
part 'batch_input.dart';
part 'batch_run.dart';


/// 批量取消信号：由进度回调抛出，外层 catch 识别为「已取消」而非「失败」。
class BatchCancelled implements Exception {
  const BatchCancelled();
  @override
  String toString() => '已取消';
}

/// 单个 jar 的处理状态
class _JarItem {
  final String path;
  String status; // 待处理 / 处理中 / 完成 / 失败
  String detail;
  int total;
  int translated;
  // 汉化输出路径（就地模式下与原 jar 同路径、文件名不变）
  String outPath = '';
  int sizeBytes = 0;
  List<UntranslatedEntry> untranslated = [];
  _JarItem(this.path) : status = '待处理', detail = '', total = 0, translated = 0;
}

/// 批量汉化 tab：一次选多个 jar，逐个走 localizeSingleJar。
/// 顶层后台任务入口：避免从 State 方法传 closure 时把不可发送的
/// State / AppConfig 一并捕获进 isolate。
Future<JarLongTailScan> _scanJarLongTailForBatch(String path) {
  return runCpuTask(() => scanJarLongTail(path));
}

Future<JarLongTailApplyResult> _applyJarLongTailForBatch(
  JarLongTailScan scan, {
  required bool writePatchouliIntoJar,
  required JarBackupMode backupMode,
}) {
  return runCpuTask(
    () => applyJarLongTail(
      scan,
      writePatchouliIntoJar: writePatchouliIntoJar,
      backupMode: backupMode,
    ),
  );
}

class BatchTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  final void Function(int)? onCountChanged;

  /// 共享失败队列；不传时每页自建一份（兼容旧调用与测试）。
  final FailureQueue? failureQueue;
  final void Function()? onFailuresChanged;
  final void Function()? onOpenDiagnostics;
  const BatchTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.onCountChanged,
    this.failureQueue,
    this.onFailuresChanged,
    this.onOpenDiagnostics,
  });

  @override
  BatchTabState createState() => BatchTabState();
}

class BatchTabState extends State<BatchTab> {
  final List<_JarItem> _items = [];
  bool _running = false;

  /// 是否同时汉化 jar 内的手册类内容（Patchouli 手册 / 服务器插件文案）。
  bool _withLongTail = true;
  bool _cancelled = false;

  /// 协作式暂停：挂在每个翻译批次之前，已完成结果保留，恢复后接着跑。
  final PauseGate _pauseGate = PauseGate();
  bool get _isPaused => _pauseGate.isPaused;
  int _done = 0;
  bool _over = false;
  // 合批翻译阶段的全局进度（跨 mod 一次调用，不再挂在单个条目上）
  String _phase = '';
  double? _progress;
  // 最近一次批处理的就地汇总（持久，不再只靠瞬时 SnackBar）：null 表示尚未完成过。
  String? _lastSummary;
  bool _lastSummaryOk = true;
  int _lastSummaryFailed = 0;
  late final FailureQueue _failureQueue =
      widget.failureQueue ??
      FailureQueue(
        '${widget.cfg.dataDir}${Platform.pathSeparator}failed_translations.json',
      );

  void _recordFailure(
    String key,
    String source,
    String reason,
    String kind, {
    String? jarPath,
  }) {
    _failureQueue.enqueue(
      FailureEntry(
        key: key,
        source: source,
        reason: reason,
        kind: failureKindFromName(kind),
        jarPath: jarPath,
      ),
    );
    widget.onFailuresChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final restorable = _restorableCount;
    final doneCount = _items.where((e) => e.status == '完成').length;
    final failCount = _items.where((e) => e.status == '失败').length;
    final pendingCount = _items.length - doneCount - failCount;
    final translatedSum = _items.fold<int>(0, (s, e) => s + e.translated);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        McToolbar(
          children: [
            OutlinedButton.icon(
              onPressed: _running ? null : _pickJars,
              icon: const Icon(Icons.playlist_add),
              label: const Text('选择多个 jar'),
            ),
            OutlinedButton.icon(
              onPressed: _running ? null : _pickFolder,
              icon: const Icon(Icons.folder_open),
              label: const Text('添加 mods 文件夹'),
            ),
            FilledButton.icon(
              onPressed: (_running || _items.isEmpty) ? null : _startBatch,
              icon: const Icon(Icons.auto_awesome),
              label: const Text('开始批量'),
            ),
            OutlinedButton.icon(
              onPressed:
                  (_running ||
                      restorable == 0 ||
                      widget.cfg.useResourcePackOutput)
                  ? null
                  : _restoreAll,
              icon: const Icon(Icons.settings_backup_restore),
              label: Text(restorable > 0 ? '一键还原备份（$restorable）' : '一键还原备份'),
            ),
            OutlinedButton.icon(
              onPressed: _items.isEmpty ? null : _clear,
              icon: const Icon(Icons.clear_all),
              label: const Text('清空列表'),
            ),
            // 手册类（jar 内 Patchouli 手册 / 服务器插件文案）开关。
            // 与整合包一键汉化口径一致，批量入口默认也开。
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.menu_book_outlined,
                  size: 15,
                  color: McColors.of(context).text2,
                ),
                const SizedBox(width: 6),
                Text(
                  '含手册类',
                  style: TextStyle(
                    fontSize: 12,
                    color: McColors.of(context).text2,
                  ),
                ),
                Switch(
                  value: _withLongTail,
                  onChanged: _running
                      ? null
                      : (v) => setState(() => _withLongTail = v),
                ),
              ],
            ),
          ],
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 14),
            child: DropTarget(
              enable: !_running,
              onDragEntered: (_) => setState(() => _over = true),
              onDragExited: (_) => setState(() => _over = false),
              onDragDone: (details) async {
                if (!mounted) return;
                setState(() => _over = false);
                await _handleDrop([for (final f in details.files) f.path]);
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 150),
                decoration: BoxDecoration(
                  color: _over ? c.grassSoft : Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: _over ? c.grass : Colors.transparent,
                    width: 2,
                  ),
                ),
                child: McCardBox(
                  padding: EdgeInsets.zero,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const McTableHead(
                        ['文件名', '大小', '词条', '状态', '操作'],
                        flexes: [5, 2, 2, 2, 3],
                      ),
                      Expanded(
                        child: _items.isEmpty
                            ? const McEmpty(
                                '点击「选择多个 jar」或「添加 mods 文件夹」\n'
                                '也可直接拖入多个 .jar 或整个 mods 文件夹（自动收集其中的 jar）',
                                icon: Icons.playlist_add,
                              )
                            : ListView.builder(
                                itemCount: _items.length,
                                itemBuilder: (context, i) =>
                                    _row(context, c, _items[i]),
                              ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        // 合批翻译实时进度条（翻译阶段有回调时显示）。
        if (_running && _progress != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
            child: LinearProgressIndicator(
              value: _progress!.clamp(0.0, 1.0),
              minHeight: 6,
              color: c.grass,
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
          child: McStatusBar(
            items: [
              McT('共 '),
              McT('${_items.length}', bold: true),
              McT(' 个 · 完成 '),
              McT('$doneCount', bold: true),
              McT(' · 待处理 $pendingCount · 失败 $failCount'),
              const McT('|'),
              McT('已译 $translatedSum 条'),
              if (_phase.isNotEmpty) const McT('|'),
              if (_phase.isNotEmpty) McT(_phase),
            ],
            trailing: [
              DropdownButton<String>(
                key: const Key('batch_output_mode'),
                value: widget.cfg.outputMode,
                isDense: true,
                underline: const SizedBox.shrink(),
                items: const [
                  DropdownMenuItem(
                    value: 'inPlace',
                    child: Text('就地替换', style: TextStyle(fontSize: 11.5)),
                  ),
                  DropdownMenuItem(
                    value: 'resourcePack',
                    child: Text('资源包 ZIP', style: TextStyle(fontSize: 11.5)),
                  ),
                ],
                onChanged: _running ? null : _setOutputMode,
              ),
              if (_running) ...[
                TextButton.icon(
                  onPressed: _togglePause,
                  icon: Icon(
                    _isPaused ? Icons.play_arrow : Icons.pause,
                    size: 15,
                  ),
                  label: Text(_isPaused ? '继续' : '暂停'),
                ),
                TextButton.icon(
                  onPressed: () {
                    _pauseGate.resume();
                    setState(() => _cancelled = true);
                  },
                  icon: const Icon(Icons.stop_circle_outlined, size: 15),
                  label: const Text('取消'),
                ),
              ],
            ],
          ),
        ),
        // 完成汇总：持久就地可见，成功绿/失败红，失败可复制清单。
        if (!_running && _failureQueue.unresolvedCount > 0)
          Container(
            margin: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: c.red.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.red.withValues(alpha: 0.35)),
            ),
            child: Row(
              children: [
                Icon(Icons.error_outline, size: 16, color: c.red),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '失败队列：${_failureQueue.unresolvedCount} 条（已自动落盘，可重试）',
                    style: TextStyle(fontSize: 12, color: c.red),
                  ),
                ),
                TextButton.icon(
                  key: const Key('batch_open_failures'),
                  onPressed: widget.onOpenDiagnostics,
                  icon: const Icon(Icons.open_in_new, size: 14),
                  label: const Text('查看'),
                ),
              ],
            ),
          ),
        // 完成汇总：持久就地可见，成功绿/失败红，失败可复制清单。
        if (!_running && _lastSummary != null)
          Container(
            margin: const EdgeInsets.fromLTRB(24, 0, 24, 12),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
            decoration: BoxDecoration(
              color: (_lastSummaryOk ? c.grass : c.red).withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: (_lastSummaryOk ? c.grass : c.red).withValues(
                  alpha: 0.4,
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  _lastSummaryOk ? Icons.check_circle : Icons.error_outline,
                  size: 16,
                  color: _lastSummaryOk ? c.grass : c.red,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _lastSummary!,
                    style: TextStyle(
                      fontSize: 12,
                      color: _lastSummaryOk ? c.grass : c.red,
                    ),
                  ),
                ),
                if (_lastSummaryFailed > 0)
                  TextButton.icon(
                    onPressed: _copyFailedList,
                    icon: const Icon(Icons.copy, size: 14),
                    label: const Text('复制失败清单'),
                  ),
                IconButton(
                  onPressed: () => setState(() => _lastSummary = null),
                  tooltip: '关闭',
                  icon: const Icon(Icons.close, size: 14),
                  visualDensity: VisualDensity.compact,
                ),
              ],
            ),
          ),
      ],
    );
  }

  /// 供其它页面（整合包汉化）把目录直接加入批量列表。
  void addInputDir(String dir) {
    if (dir.trim().isEmpty || !Directory(dir).existsSync()) return;
    unawaited(_addFolder(dir));
  }
}
