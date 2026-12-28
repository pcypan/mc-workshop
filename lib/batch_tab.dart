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

  /// 供其它页面（整合包汉化）把目录直接加入批量列表。
  void addInputDir(String dir) {
    if (dir.trim().isEmpty || !Directory(dir).existsSync()) return;
    unawaited(_addFolder(dir));
  }

  /// 处理一次拖放：文件夹展开成 jar 清单，单个文件直接加入。
  /// 支持一次拖入「多个文件夹 + 多个 jar」的混合情况。
  Future<void> _handleDrop(List<String> paths) async {
    final files = <String>[];
    final dirs = <String>[];
    for (final path in paths) {
      if (path.isEmpty) continue;
      if (FileSystemEntity.isDirectorySync(path)) {
        dirs.add(path);
      } else {
        files.add(path);
      }
    }
    if (!mounted) return;
    if (files.isNotEmpty) _addPaths(files);
    for (final dir in dirs) {
      if (!mounted) return;
      await _addFolder(dir);
    }
  }

  /// 把一个 mods 文件夹里的 jar 全部加入批量列表。
  Future<void> _addFolder(String dirPath) async {
    final r = await collectJarsFromDir(dirPath);
    if (!mounted) return;
    final parts = dirPath
        .replaceAll('\\', '/')
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    final label = parts.isEmpty ? dirPath : parts.last;
    if (r.jars.isEmpty) {
      widget.onWarn(
        '文件夹「$label」里没有可汉化的 .jar'
        '${r.skippedDisabled > 0 ? '（有 ${r.skippedDisabled} 个 .jar.disabled 已禁用文件）' : ''}',
      );
      return;
    }
    _addPaths(r.jars, source: label);
    if (r.skippedLocalized > 0) {
      widget.onLog('已跳过 ${r.skippedLocalized} 个旧版汉化产物 *_zh_cn.jar（避免二次汉化）');
    }
    if (r.skippedDisabled > 0) {
      widget.onLog('已跳过 ${r.skippedDisabled} 个 .jar.disabled（PCL 已禁用的 mod）');
    }
    if (r.truncated) {
      widget.onWarn('「$label」条目过多，只扫描了前 ${r.scanned} 个条目');
    }
  }

  Future<void> _pickFolder() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择 mods 文件夹（自动添加其中的 .jar）',
    );
    if (dir == null || !mounted) return;
    await _addFolder(dir);
  }

  /// 把一批路径加入列表（过滤 .jar、去重；与「添加文件夹」一致地跳过
  /// 旧版汉化产物 *_zh_cn.jar、PCL 禁用文件 *.jar.disabled（含序号备份
  /// *.jar.disabled.N），以及**无语言文件的
  /// 库/优化/工具类 mod**——后者加进批量必然「未找到语言文件」失败，从源头跳过）。
  void _addPaths(List<String> paths, {String? source}) {
    var added = 0;
    var skippedNoLang = 0;
    var skippedBad = 0;
    for (final p in paths) {
      final name = p.split(Platform.pathSeparator).last;
      final lower = name.toLowerCase();
      if (lower.isEmpty) continue;
      if (lower.endsWith('_zh_cn.jar')) {
        widget.onWarn('已忽略旧版汉化产物（避免二次汉化）：$name');
        continue;
      }
      // 禁用判断要放在 .jar 判断之前：.jar.disabled.N 并不以 .jar 结尾，
      // 否则会被当成「非 jar 文件」报出误导性提示。
      if (isDisabledModFileName(name)) {
        widget.onWarn('已忽略禁用 / 备份文件（PCL 已禁用）：$name');
        continue;
      }
      if (!lower.endsWith('.jar')) {
        widget.onWarn('已忽略非 jar 文件：$name');
        continue;
      }
      if (_items.any((e) => e.path == p)) continue;
      // 探测是否含可汉化语言文件：库/优化/工具类 mod 没有语言文件，
      // 加入后必定「未找到语言文件」失败，这里从源头排除。
      List<String> langs;
      try {
        langs = findLangFiles(p);
      } catch (_) {
        skippedBad++;
        continue;
      }
      if (langs.isEmpty) {
        skippedNoLang++;
        continue;
      }
      final item = _JarItem(p);
      try {
        item.sizeBytes = File(p).lengthSync();
      } catch (_) {}
      _items.add(item);
      added++;
    }
    setState(() {});
    widget.onCountChanged?.call(_items.length);
    if (added > 0) {
      widget.onLog(
        source == null
            ? '已添加 $added 个 jar 到批量列表'
            : '从「$source」添加了 $added 个 jar',
      );
    }
    if (skippedNoLang > 0) {
      widget.onLog(
        '已跳过 $skippedNoLang 个无语言文件的 jar'
        '（库/优化/工具类 mod，无需汉化）',
      );
    }
    if (skippedBad > 0) {
      widget.onWarn('已忽略 $skippedBad 个无法读取的 jar（可能损坏）');
    }
  }

  Future<void> _pickJars() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择多个 Minecraft mod (.jar)',
      type: FileType.custom,
      allowedExtensions: ['jar'],
      allowMultiple: true,
    );
    if (result == null) return;
    _addPaths([for (final f in result.files) f.path ?? '']);
  }

  /// 页面内快捷切换输出模式，与设置页共用同一份配置。
  void _setOutputMode(String? value) {
    if (value == null || value == widget.cfg.outputMode) return;
    setState(() => widget.cfg.outputMode = value);
    widget.cfg.saveConfig();
    widget.onLog(
      value == 'resourcePack'
          ? '批量输出模式：标准资源包（原 JAR 不动）'
          : '批量输出模式：就地替换（原版另存 .disabled）',
    );
  }

  void _togglePause() {
    _pauseGate.toggle();
    if (!mounted) return;
    setState(() {
      _phase = _pauseGate.isPaused ? '已暂停（已完成批次已自动保存）' : '继续执行…';
    });
    widget.onLog(_pauseGate.isPaused ? '批量翻译已暂停' : '批量翻译已恢复');
  }

  void _clear() {
    setState(() {
      _items.clear();
      _done = 0;
      _lastSummary = null;
    });
    widget.onCountChanged?.call(0);
  }

  /// 复制失败清单到剪贴板，就地卡与 SnackBar 共用同一份明细。
  void _copyFailedList() {
    final failed = _items.where((e) => e.status == '失败').toList();
    final lines = failed
        .map((e) {
          final name = e.path.split(RegExp(r'[\\/]')).last;
          return '$name：${e.detail.isEmpty ? '未知错误' : e.detail}';
        })
        .join('\n');
    final detailed = _failureQueue.toText();
    final text = detailed.isEmpty
        ? '批量汉化失败清单：\n$lines'
        : '批量汉化失败清单：\n$lines\n\n词条级失败：\n$detailed';
    Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('失败清单已复制，可粘贴到日志或反馈中'),
        duration: Duration(seconds: 2),
      ),
    );
  }

  String _fmtSize(int bytes) {
    if (bytes <= 0) return '—';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }

  Future<void> _startBatch() async {
    final statsStore = StatsStore(
      '${widget.cfg.dataDir}${Platform.pathSeparator}stats.json',
    );
    final stopwatch = Stopwatch()..start();
    var mods = 0;
    var keys = 0;
    var translated = 0;
    var glossaryHit = 0;
    setState(() {
      _running = true;
      _cancelled = false;
      _done = 0;
      _phase = '';
      _progress = null;
      _lastSummary = null;
    });

    // 登记到全局任务中心：Esc / 任务中心的取消入口等价于按本页「取消」按钮。
    // 只登记取消入口，不接管本页既有的 _cancelled 协作式取消逻辑。
    TaskRegistry.instance.register(
      id: 'batch_tab_translate',
      label: '批量汉化',
      cancel: () {
        // 暂停中被取消：先 resume 让挂起的 worker 醒来检查取消标志。
        _pauseGate.resume();
        if (mounted) setState(() => _cancelled = true);
      },
    );

    // 外层 try/finally：任何未捕获异常都必须复位 _running 并结束任务中心条目，
    // 否则「开始汉化」永久禁用、任务中心永久挂一个运行中任务，只能重启软件。
    // 内层（阶段2/3）的单模失败 catch 继续生效，这里是最后的兜底。
    var settled = false; // 正常路径已收尾时置 true，避免 finally 重复收尾
    try {
      final pending = <_JarItem>[
        for (final it in _items)
          if (it.status != '完成' && it.status != '处理中') it,
      ];
      final byPath = <String, _JarItem>{for (final it in pending) it.path: it};

      void resetPending() {
        if (!mounted) return;
        setState(() {
          for (final it in pending) {
            if (it.status == '处理中') {
              it.status = '待处理';
              it.detail = '已取消（未完成，可重新开始）';
            }
          }
        });
      }

      // 有效词库全程复用同一实例：
      // ① 命中启动预热/上次合并的缓存，不在主线程再合并一次；
      // ② 命中模糊索引缓存（按词库实例 identity），否则阶段 3 重算会再建一次索引。
      final effectiveGlossary = await widget.cfg.effectiveGlossaryAsync();

      // —— 阶段 1：一次性解析全部 jar（本地、单项失败隔离）——
      final prepared = await prepareBatchJars(
        [for (final it in pending) it.path],
        glossary: effectiveGlossary,
        useFuzzy: widget.cfg.useFuzzy,
        termTypes: widget.cfg.fuzzyTermTypes,
        isCancelled: () => _cancelled,
        onPhase: (path, phase) {
          final it = byPath[path];
          if (it != null && mounted) {
            setState(() {
              it.status = '处理中';
              it.detail = phase;
            });
          }
        },
      );
      for (final e in prepared.errors.entries) {
        final it = byPath[e.key];
        if (it != null && mounted) {
          setState(() {
            it.status = '失败';
            it.detail = e.value;
          });
        }
        widget.onWarn(
          '批量解析失败 ${e.key.split(Platform.pathSeparator).last}：${e.value}',
        );
        _recordFailure(
          e.key.split(RegExp(r'[\\/]')).last,
          '',
          e.value,
          'parse',
          jarPath: e.key,
        );
      }

      // —— 阶段 1.5（翻译前）：对原版 jar 锁定项目身份并落表 ——
      // 此刻 jar 尚未改写、哈希与官方一致，是唯一能靠哈希反查项目的窗口。
      // 失败静默（只影响映射表完整度），绝不阻断翻译；大量 mod 时也只多几次
      // 网络请求，且全部在后台、不逐条 setState。
      if (prepared.ok.isNotEmpty && !_cancelled) {
        try {
          // 翻译前哈希锁定写动态表，静态对照表保持固定不变。
          final tablePath =
              '${widget.cfg.dataDir}${Platform.pathSeparator}$kModsNameFileName';
          final captured = await captureModIdentitiesBeforeTranslation([
            for (final p in prepared.ok) p.jarPath,
          ], tablePath: tablePath);
          if (captured.identified > 0) {
            widget.onLog('已锁定 mod 身份：$captured（翻译后按文件名显示中文）');
          }
        } catch (_) {
          // 身份锁定是增强项，失败不影响翻译。
        }
      }

      // —— 阶段 2：跨 mod 合批翻译（后端只调一次，批次能装满）——
      var batchTr = <String, Map<String, String>>{};
      var translationReady = false;
      if (prepared.ok.isNotEmpty && !_cancelled) {
        // 引擎与缓存只建一次，跨 jar 复用（豆包 B2）
        final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
        final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
        // 免费引擎的进度是每 5 条回调一次，合批后一次调用可能触发上千次；
        // 只做 200ms 节流刷新，避免整页 setState 把 UI 拖卡。
        DateTime? lastPhaseUpdate;
        final backend = engineToBackend(
          engine,
          widget.cfg.engine,
          cache: cache,
          useCache: widget.cfg.useCache,
          progressCb: (done, total) {
            // 取消下推到批次循环内：停止派发新批次，不用等整轮跑完
            if (_cancelled) throw const BatchCancelled();
            final now = DateTime.now();
            if (lastPhaseUpdate == null ||
                now.difference(lastPhaseUpdate!).inMilliseconds >= 200) {
              lastPhaseUpdate = now;
              if (mounted) {
                setState(() {
                  _phase = '合批翻译 $done/$total';
                  _progress = total <= 0
                      ? null
                      : (done / total).clamp(0.0, 1.0);
                });
              }
              TaskRegistry.instance.updateProgress(
                'batch_tab_translate',
                total <= 0 ? null : (done / total).clamp(0.0, 1.0),
              );
            }
          },
          // 暂停门闸：每批翻译前 await，暂停时挂起、恢复后继续。
          waitBeforeNext: _pauseGate.wait,
          onFailure: (key, source, reason, kind) =>
              _recordFailure(key, source, reason, kind),
        );
        try {
          if (mounted) setState(() => _phase = '合批翻译中…');
          final tr = await translateBatchJars(prepared.ok, backend: backend);
          batchTr = tr.byJar;
          translationReady = true;
          for (final w in tr.warnings) {
            widget.onWarn(w);
          }
          widget.onLog(
            '合批翻译完成：${tr.originalTexts} 条待译 → 去重后 ${tr.uniqueTexts} 条'
            '（少发 ${tr.savedRequests} 条）'
            '${tr.calledBackend ? '' : '，全部命中本地词库/缓存'}',
          );
        } on BatchCancelled {
          resetPending();
          widget.onLog('已取消批量处理（翻译阶段）');
        } catch (e) {
          widget.onWarn('批量翻译失败：$e');
          _recordFailure('batch', '', '批量翻译失败：$e', 'batch');
          if (mounted) {
            setState(() {
              for (final p in prepared.ok) {
                final it = byPath[p.jarPath];
                if (it != null) {
                  it.status = '失败';
                  it.detail = '批量翻译失败：$e';
                }
              }
            });
          }
        }
      } else if (_cancelled) {
        resetPending();
        widget.onLog('已取消批量处理');
      }

      // —— 阶段 3：逐 mod 打包 / 汇总导出资源包 ——
      final resourceItems = <ResourcePackExportItem>[];
      final resourceWarnings = <String>[];

      /// 手册类的附加资源包条目（Patchouli zh_cn JSON），随批量包一起导出。
      final ltExtraEntries = <String, List<int>>{};
      var ltTexts = 0;
      final ltCache = _withLongTail
          ? await TranslateCache.loadAsync(widget.cfg.cachePath)
          : null;
      final ltBackend = _withLongTail
          ? engineToBackend(
              buildEngine(widget.cfg.backend, widget.cfg.engine),
              widget.cfg.engine,
              cache: ltCache!,
              useCache: widget.cfg.useCache,
            )
          : null;
      if (translationReady && !_cancelled) {
        var done = 0;
        for (final p in prepared.ok) {
          if (_cancelled) {
            widget.onLog('已取消批量处理（已完成 $done 个）');
            break;
          }
          final it = byPath[p.jarPath]!;
          if (mounted) setState(() => it.detail = '打包中…');
          try {
            // 手册类（本 jar 内的 Patchouli 手册 / 服务器插件文案）：与语言文件
            // 共用同一引擎与术语表；资源包模式下手册条目并入批量包，插件就地写回。
            if (ltBackend != null) {
              final ltJarPath = p.jarPath;
              final ltScan = await _scanJarLongTailForBatch(ltJarPath);
              if (!ltScan.isEmpty) {
                if (ltScan.hasPending) {
                  if (mounted) setState(() => it.detail = '手册类汉化中…');
                  final lt = await translateJarLongTail(
                    ltScan,
                    ltBackend,
                    glossary: effectiveGlossary,
                    useFuzzy: widget.cfg.useFuzzy,
                    termTypes: widget.cfg.fuzzyTermTypes,
                  );
                  final writePatchouliIntoJar =
                      !widget.cfg.useResourcePackOutput;
                  final backupMode = widget.cfg.jarBackupMode;
                  final applied = await _applyJarLongTailForBatch(
                    ltScan,
                    writePatchouliIntoJar: writePatchouliIntoJar,
                    backupMode: backupMode,
                  );
                  ltExtraEntries.addAll(applied.patchouliEntries);
                  ltTexts += lt.appliedTexts;
                  resourceWarnings.addAll(lt.warnings);
                  resourceWarnings.addAll(applied.warnings);
                  // 插件文案装不进资源包：写了就等于改了原 jar，必须如实记一笔。
                  if (widget.cfg.useResourcePackOutput &&
                      applied.pluginTextsWritten > 0) {
                    resourceWarnings.add(
                      '服务器插件文案无法走资源包，已就地写回 ${ltScan.jarName}'
                      '（${applied.pluginTextsWritten} 条，原版见 .disabled 备份）',
                    );
                  }
                  widget.onLog(
                    '手册类：${ltScan.jarName} · ${ltScan.label} · '
                    '${lt.appliedTexts} 条',
                  );
                } else {
                  widget.onLog('手册类：${ltScan.jarName} ${ltScan.skipReason}');
                }
              }
            }
            final merged = mergedTranslationsForJar(p, batchTr[p.jarPath]);
            if (widget.cfg.useResourcePackOutput) {
              // 资源包模式：本阶段只收集条目，循环结束后一次性导出一个 ZIP。
              resourceItems.add(
                ResourcePackExportItem(
                  jarPath: p.jarPath,
                  prep: p.prep,
                  translations: merged,
                ),
              );
              final untranslated = findUntranslatedKeys(
                p.prep.baseFlat,
                merged,
              );
              final itemTranslated = countTranslatedKeys(
                merged,
                p.prep.baseTranslations,
                p.prep.prefilled,
              );
              mods++;
              keys += p.prep.baseFlat.length;
              translated += itemTranslated;
              glossaryHit += p.prep.prefilled.length;
              it.untranslated = untranslated;
              if (mounted) {
                setState(() {
                  it.status = '完成';
                  it.total = p.prep.baseFlat.length;
                  it.translated = itemTranslated;
                  it.detail =
                      '${p.prep.baseFlat.length} 条，翻译 $itemTranslated 条 · 已纳入资源包';
                });
              }
              if (untranslated.isNotEmpty) {
                widget.onLog('⚠ ${untranslated.length} 个键仍是英文/为空（可在列表右侧查看）');
                for (final u in untranslated) {
                  _recordFailure(
                    u.key,
                    u.source,
                    '资源包导出后仍未翻译，保留原文',
                    'general',
                    jarPath: p.jarPath,
                  );
                }
              }
              widget.onLog(
                '已纳入资源包：${p.jarPath.split(Platform.pathSeparator).last}',
              );
            } else {
              final result = await packLocalization(
                p.jarPath,
                p.prep,
                merged,
                glossary: effectiveGlossary,
                mergeBackToGlossary: widget.cfg.mergeBack,
                backupMode: widget.cfg.jarBackupMode,
                // 就地模式：汉化产物占用原文件名，原版另存 .disabled。
                inPlace: true,
              );
              mods++;
              keys += result.totalKeys;
              glossaryHit += result.prefilledKeys;
              if (result.signedSkipped) {
                // 签名 jar 不写回：不能算「已完成/已翻译」，否则 UI 会显示一条
                // 「翻译 N 条 → （空路径）」的假成功。跳过时不计入 translated，
                // 状态明确写「跳过」并提示改走资源包；词库仍可回填（译文没白翻）。
                widget.onWarn(
                  '${p.jarPath.split(Platform.pathSeparator).last}：'
                  'jar 带签名，已跳过就地改写（避免 Forge 指纹校验崩溃），请改用资源包模式导出',
                );
                if (result.mergedGlossary != null) {
                  final added = widget.cfg.mergeBackGlossary(
                    result.mergedGlossary!,
                  );
                  if (added > 0) {
                    unawaited(
                      widget.cfg.persistGlossaryInBackground().catchError((
                        Object e,
                      ) {
                        widget.onLog('词库后台保存失败：$e');
                      }),
                    );
                  }
                }
                it.untranslated = result.untranslated;
                if (mounted) {
                  setState(() {
                    it.status = '跳过';
                    it.outPath = '';
                    it.total = result.totalKeys;
                    it.translated = 0;
                    it.detail =
                        '带签名，未写回（原 jar 未改动）；请改用资源包模式导出'
                        '（${result.totalKeys} 条已翻译，可导出为资源包）';
                  });
                }
                widget.onLog(
                  '批量跳过：${p.jarPath.split(Platform.pathSeparator).last}'
                  '（带签名，未写回；共 ${result.totalKeys} 条译文可改走资源包）',
                );
              } else {
                translated += result.translatedKeys;
                if (result.mergedGlossary != null) {
                  // 只把「本次新学到的词条」增量并入「我的词库」，
                  // 绝不整体替换、绝不覆盖用户手改词条（修复词库被重置）。
                  final added = widget.cfg.mergeBackGlossary(
                    result.mergedGlossary!,
                  );
                  if (added > 0) {
                    unawaited(
                      widget.cfg.persistGlossaryInBackground().catchError((
                        Object e,
                      ) {
                        widget.onLog('词库后台保存失败：$e');
                      }),
                    );
                  }
                }
                final untranslated = result.untranslated;
                it.untranslated = untranslated;
                if (mounted) {
                  setState(() {
                    it.status = '完成';
                    it.outPath = result.outPath;
                    it.total = result.totalKeys;
                    it.translated = result.translatedKeys;
                    it.detail =
                        '${result.totalKeys} 条，翻译 ${result.translatedKeys} 条'
                        '${untranslated.isNotEmpty ? '，${untranslated.length} 键未翻译' : ''} → ${result.outPath}';
                  });
                }
                if (untranslated.isNotEmpty) {
                  widget.onLog('⚠ ${untranslated.length} 个键仍是英文/为空（可在列表右侧查看）');
                  for (final u in untranslated) {
                    _recordFailure(
                      u.key,
                      u.source,
                      '打包后仍未翻译，保留原文',
                      'general',
                      jarPath: p.jarPath,
                    );
                  }
                }
                widget.onLog(
                  '批量完成：${p.jarPath.split(Platform.pathSeparator).last}'
                  '（${result.totalKeys} 条，术语表命中 ${result.prefilledKeys}，翻译 ${result.translatedKeys}）',
                );
              }
              // 合批 warnings 已在阶段 2 统一报过，这里只剩备份告警
              for (final w in result.warnings1) {
                widget.onWarn(w);
              }
            }
          } catch (e) {
            if (e is BatchCancelled) {
              resetPending();
              widget.onLog(
                '已取消：${p.jarPath.split(Platform.pathSeparator).last}',
              );
              break;
            }
            if (mounted) {
              setState(() {
                it.status = '失败';
                it.detail = '$e';
              });
            }
            widget.onWarn(
              '批量失败 ${p.jarPath.split(Platform.pathSeparator).last}：$e',
            );
            _recordFailure(
              p.jarPath.split(RegExp(r'[\\/]')).last,
              '',
              '$e',
              'pack',
              jarPath: p.jarPath,
            );
          }
          done++;
          if (mounted) setState(() => _done = done);
        }
        if (resourceItems.isNotEmpty && !_cancelled) {
          try {
            final outcome = await exportTranslationResourcePack(
              resourceItems,
              defaultBatchPackPath(widget.cfg.dataDir),
              packFormat: workshopPackFormatForVersion(
                widget.cfg.workshopMcVersion,
              ),
              glossary: effectiveGlossary,
              mergeBackToGlossary: widget.cfg.mergeBack,
              extraEntries: ltExtraEntries,
            );
            resourceWarnings.addAll(outcome.warnings);
            if (outcome.mergedGlossary != null) {
              final added = widget.cfg.mergeBackGlossary(
                outcome.mergedGlossary!,
              );
              if (added > 0) {
                unawaited(
                  widget.cfg.persistGlossaryInBackground().catchError((
                    Object e,
                  ) {
                    widget.onLog('词库后台保存失败：$e');
                  }),
                );
              }
            }
            final byJarPath = {for (final it in _items) it.path: it};
            for (final item in resourceItems) {
              final it = byJarPath[item.jarPath];
              if (it == null) continue;
              if (mounted) {
                setState(() {
                  it.outPath = outcome.path;
                  it.detail = '${it.detail} → ${outcome.path}';
                });
              }
            }
            widget.onLog(
              '资源包导出完成：${outcome.entryCount} 个 Mod / '
              '${outcome.fileCount} 个语言文件 → ${outcome.path}',
            );
          } catch (e) {
            widget.onWarn('资源包导出失败：$e');
            _recordFailure('resource_pack', '', '资源包导出失败：$e', 'pack');
            for (final item in resourceItems) {
              final it = byPath[item.jarPath];
              if (it == null) continue;
              if (mounted) {
                setState(() {
                  it.status = '失败';
                  it.detail = '资源包导出失败：$e';
                });
              }
            }
          }
        }
      }
      if (ltTexts > 0) {
        widget.onLog(
          '手册类共处理 $ltTexts 条'
          '${ltExtraEntries.isNotEmpty ? '（${ltExtraEntries.length} 个手册条目并入资源包）' : ''}',
        );
      }
      for (final w in resourceWarnings) {
        widget.onWarn(w);
      }
      resetPending(); // 取消时把仍停在「处理中」的条目恢复为可重新开始
      // 无论正常结束还是取消，只要处理过模组就记录统计
      stopwatch.stop();
      if (mods > 0) {
        statsStore.record(
          StatsEntry(
            time: DateTime.now(),
            mods: mods,
            keys: keys,
            translated: translated,
            glossaryHit: glossaryHit,
            durationMs: stopwatch.elapsedMilliseconds,
            source: 'batch',
          ),
        );
      }
      final failed = _items.where((e) => e.status == '失败').toList();
      final elapsed = stopwatch.elapsedMilliseconds;
      final seconds = (elapsed / 1000).toStringAsFixed(1);
      // 成功补详细汇总 + 耗时；失败就地持久可见（不再只靠瞬时 SnackBar）。
      final cancelled = _cancelled;
      _pauseGate.resume(); // 清掉可能残留的暂停态
      TaskRegistry.instance.finish(
        'batch_tab_translate',
        status: cancelled ? TaskStatus.cancelled : TaskStatus.done,
      );
      final summaryOk =
          !cancelled &&
          failed.isEmpty &&
          _done == _items.length &&
          _items.isNotEmpty;
      final summary = cancelled
          ? '批量处理已取消：$_done/${_items.length} 完成 · 耗时 $seconds 秒'
          : '批量处理完成：$_done/${_items.length} 成功 · '
                '已译 $translated 条 · 耗时 $seconds 秒'
                '${failed.isEmpty ? '' : ' · ${failed.length} 个失败'}';
      if (mounted) {
        setState(() {
          _running = false;
          _phase = '';
          _progress = null;
          _lastSummary = summary;
          _lastSummaryOk = summaryOk;
          _lastSummaryFailed = failed.length;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(summary),
            action: failed.isEmpty
                ? null
                : SnackBarAction(label: '复制失败清单', onPressed: _copyFailedList),
          ),
        );
      }
      settled = true; // 正常路径已完整收尾
    } catch (e) {
      widget.onWarn('批量汉化异常中止：$e');
      if (mounted) {
        setState(() {
          _lastSummary = '批量汉化异常中止：$e';
          _lastSummaryOk = false;
        });
      }
    } finally {
      // 异常路径没走到上面的正常收尾：这里兜底复位，杜绝按钮/任务永久锁死。
      _pauseGate.resume();
      if (!settled) {
        TaskRegistry.instance.finish(
          'batch_tab_translate',
          status: _cancelled ? TaskStatus.cancelled : TaskStatus.error,
        );
        if (mounted) {
          setState(() {
            _running = false;
            _phase = '';
            _progress = null;
          });
        }
      }
    }
  }
}
