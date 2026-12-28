/// 工具 · 运行与诊断（效果图 28）。
///
/// 把翻译失败队列、应用日志、任务进度快照、下载失败统一收进一个诊断页：
/// 左侧按页签查看并处理，右侧是诊断概览、一键脱敏诊断包与最近应用日志。
/// 原有重试语义保持不变：只重试有原文的条目，成功译文写回用户词库。
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core/backend_factory.dart';
import 'core/context_prompt.dart';
import 'core/diagnostics/diagnostic_bundle.dart';
import 'core/diagnostics/translate_diagnostics.dart';
import 'core/openai_translate.dart';
import 'main.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// 重试时的翻译后端；生产走 [engineToBackend]，测试可注入假后端。
typedef RetryBackend = Future<(Map<String, String>, List<String>)> Function(
  Map<String, String> flat,
);

class FailureQueueTab extends StatefulWidget {
  final AppConfig cfg;
  final FailureQueue? failureQueue;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  final void Function()? onFailuresChanged;

  /// 仅用于测试注入；为空时按当前 API 配置现场构造后端。
  final RetryBackend? retryBackend;

  /// 主页面最新运行日志（最新在前）；为空时回退到翻译日志。
  final String logText;

  const FailureQueueTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.failureQueue,
    this.onFailuresChanged,
    this.retryBackend,
    this.logText = '',
  });

  @override
  State<FailureQueueTab> createState() => _FailureQueueTabState();
}

class _FailureQueueTabState extends State<FailureQueueTab> {
  late final FailureQueue _queue =
      widget.failureQueue ??
      FailureQueue(
        '${widget.cfg.dataDir}${Platform.pathSeparator}failed_translations.json',
      );
  late final TranslationLogSink _logSink = TranslationLogSink(
    '${widget.cfg.dataDir}${Platform.pathSeparator}translate_log.jsonl',
  );
  late final TaskProgressStore _progressStore = TaskProgressStore(
    '${widget.cfg.dataDir}${Platform.pathSeparator}task_progress.json',
  );
  bool _retrying = false;
  bool _packingBundle = false;
  String _bundleMsg = '';
  bool _bundleOk = true;
  String _tab = 'failed';

  void _refresh() {
    if (mounted) setState(() {});
    widget.onFailuresChanged?.call();
  }

  Future<void> _retryFailed() async {
    if (_retrying) return;
    final items = _queue.unresolved
        .where((e) => e.source.trim().isNotEmpty)
        .toList();
    if (items.isEmpty) {
      widget.onWarn('没有可重试的条目（无原文的解析/打包失败不参与重试）');
      return;
    }
    setState(() => _retrying = true);
    try {
      final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
      if (!engine.isConfigured) {
        widget.onWarn('后端「${engine.name}」未配置，请先到设置页填写');
        return;
      }
      // 与工坊/批量翻译保持同一套配置：换 API Key、多 Key 池、交叉验证、
      // 上下文提示词都必须在「重试」时同样生效。
      String Function(String, List<String>)? promptBuilder;
      if (widget.cfg.useContextPrompt) {
        // 重试路径紧跟用户点击：缓存当前有效（启动预热已完成且词库未变）时同步
        // 返回，保住按钮即时恢复；缓存已失效（预热未完成或刚写入新词）才到后台
        // 合并，避免在主线程重算十几万条词库冻结一秒多。
        final glossary =
            widget.cfg.warmEffectiveGlossary ??
            await widget.cfg.effectiveGlossaryAsync();
        if (!mounted) return;
        if (glossary.isNotEmpty) {
          promptBuilder = (base, batchKeys) => buildContextPrompt(
            base,
            glossary: glossary,
            batchKeys: batchKeys,
          );
        }
      }
      // 仅默认引擎后端需要读缓存；注入的 retryBackend（测试 / 调用方自带）
      // 不读盘，避免白白加载解析一遍几 MB 的缓存文件。
      final retryCache = widget.retryBackend != null
          ? null
          : await TranslateCache.loadAsync(widget.cfg.cachePath);
      final backend =
          widget.retryBackend ??
          engineToBackend(
            engine,
            widget.cfg.engine,
            cache: retryCache!,
            useCache: widget.cfg.useCache,
            apiKeys: widget.cfg.apiKeys,
            verifyModel: widget.cfg.verifyModel,
            verifyApiKey: widget.cfg.effectiveVerifyApiKey,
            verifyBaseUrl: widget.cfg.verifyBaseUrl,
            promptBuilder: promptBuilder,
          );
      // key 直接用原文：同一个英文短句只请求一次。
      final flat = <String, String>{for (final e in items) e.source: e.source};
      final (translated, warnings) = await backend(flat);
      for (final w in warnings) {
        widget.onWarn(w);
      }

      // 关键：一次性合并全部译文。mergeBackGlossary 每次调用都会
      // buildTermIndex 全量重建词库索引；逐条调用时「N 条失败 × 10 万词条」
      // 会同步跑在 UI isolate 上，表现为面板灰屏卡死。
      final learned = <String, String>{};
      translated.forEach((source, zh) {
        final z = zh.trim();
        if (z.isEmpty || z == source) return;
        learned[source] = z;
      });
      final added = learned.isEmpty ? 0 : widget.cfg.mergeBackGlossary(learned);
      if (added > 0) {
        unawaited(
          widget.cfg.persistGlossaryInBackground().catchError((Object e) {
            widget.onLog('词库后台保存失败：$e');
          }),
        );
      }
      final resolved = _queue.resolveWhere((e) {
        final zh = translated[e.source]?.trim();
        return zh != null && zh.isNotEmpty && zh != e.source;
      });
      widget.onLog('失败项重试完成：修复 $resolved 条，写入用户词库 $added 条');
      _refresh();
    } catch (e) {
      widget.onWarn('失败项重试失败：$e');
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  Future<void> _copyFailed() async {
    final text = _queue.toText();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('失败清单已复制')));
    }
  }

  void _clearFailed() {
    _queue.clear();
    widget.onLog('失败队列已清空');
    _refresh();
  }

  List<String> _appLines() {
    final raw = widget.logText
        .split('\n')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (raw.isNotEmpty) return raw;
    return _logSink.recent(limit: 120).reversed.toList();
  }

  void _openPath(String path) {
    try {
      if (Platform.isWindows) {
        Process.start('explorer.exe', [path], mode: ProcessStartMode.detached);
      }
    } catch (_) {}
  }

  void _makeBundle() {
    if (_packingBundle) return;
    setState(() {
      _packingBundle = true;
      _bundleMsg = '';
    });
    try {
      final lines = _appLines();
      final res = buildDiagnosticBundle(
        widget.cfg,
        options: DiagnosticBundleOptions(recentLog: lines.take(120).toList()),
      );
      if (res.ok) {
        widget.onLog('已导出脱敏诊断包：${res.path}');
        setState(() {
          _packingBundle = false;
          _bundleOk = true;
          _bundleMsg = '已生成诊断包：${_baseName(res.path)}';
        });
        if (mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('诊断包已生成：${res.path}')));
        }
      } else {
        widget.onWarn('诊断包生成失败：${res.message}');
        setState(() {
          _packingBundle = false;
          _bundleOk = false;
          _bundleMsg = res.message;
        });
      }
    } catch (e) {
      widget.onWarn('诊断包生成失败：$e');
      setState(() {
        _packingBundle = false;
        _bundleOk = false;
        _bundleMsg = '$e';
      });
    }
  }

  Future<void> _exportLog() async {
    final lines = _appLines();
    if (lines.isEmpty) {
      widget.onWarn('当前没有可导出的日志');
      return;
    }
    try {
      final stamp = DateTime.now()
          .toIso8601String()
          .replaceAll(RegExp(r'[:T]'), '-')
          .split('.')
          .first;
      final dest = await FilePicker.platform.saveFile(
        dialogTitle: '导出当前日志',
        fileName: 'mc-workshop-log-$stamp.log',
        type: FileType.custom,
        allowedExtensions: const ['log', 'txt'],
      );
      if (dest == null || dest.trim().isEmpty) return;
      await File(dest).writeAsString(lines.join('\n'));
      widget.onLog('已导出应用日志：$dest');
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('日志已导出：$dest')));
      }
    } catch (e) {
      widget.onWarn('导出日志失败：$e');
    }
  }

  String _baseName(String path) {
    final parts = path.split(RegExp(r'[\\/]')).where((e) => e.isNotEmpty);
    return parts.isEmpty ? path : parts.last;
  }

  String _kindLabel(TranslateFailureKind kind) {
    switch (kind) {
      case TranslateFailureKind.batch:
        return '批次失败';
      case TranslateFailureKind.missingKey:
        return '缺键';
      case TranslateFailureKind.placeholder:
        return '校验失败';
      case TranslateFailureKind.engine:
        return '引擎失败';
      case TranslateFailureKind.parse:
        return '解析失败';
      case TranslateFailureKind.pack:
        return '打包失败';
      case TranslateFailureKind.general:
        return '翻译失败';
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final failed = _queue.unresolved;
    final progress = _progressStore.snapshots();
    final appLines = _appLines();
    final retryable = failed.where((e) => e.source.trim().isNotEmpty).length;
    final skipped = failed.length - retryable;
    final resumable = progress
        .where((p) => p.status != 'done' && p.status != 'error')
        .length;
    final downloadFailures = progress
        .where(
          (p) =>
              p.status == 'error' &&
              (p.label.contains('下载') ||
                  p.label.contains('安装') ||
                  p.label.contains('更新')),
        )
        .toList();
    final errCount = appLines
        .where(
          (l) =>
              l.contains('[ERROR]') ||
              l.contains('错误') ||
              l.contains('异常') ||
              l.contains('失败'),
        )
        .length;

    final header = Padding(
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '工具',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: c.text,
              height: 1.15,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '查看应用日志、翻译失败队列和任务进度快照，导出脱敏诊断包。',
            style: TextStyle(fontSize: 12.5, color: c.muted),
          ),
        ],
      ),
    );

    final tabs = _tabsRow(
      c,
      failed.length,
      onRetry: (_retrying || retryable == 0) ? null : _retryFailed,
      onCopy: failed.isEmpty ? null : _copyFailed,
      onClear: failed.isEmpty ? null : _clearFailed,
    );

    return LayoutBuilder(
      builder: (context, cons) {
        final wide = cons.maxWidth >= 980;
        if (wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                child: tabs,
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        flex: 7,
                        child: _mainCard(
                          c,
                          failed,
                          progress,
                          appLines,
                          downloadFailures,
                          shrink: false,
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 3,
                        child: SingleChildScrollView(
                          child: _sideColumn(
                            c,
                            appLines,
                            errorCount: errCount,
                            retryable: retryable,
                            skipped: skipped,
                            resumable: resumable,
                            downloadFailed: downloadFailures.length,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        }
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                child: tabs,
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _mainCard(
                      c,
                      failed,
                      progress,
                      appLines,
                      downloadFailures,
                      shrink: true,
                    ),
                    const SizedBox(height: 14),
                    _sideColumn(
                      c,
                      appLines,
                      errorCount: errCount,
                      retryable: retryable,
                      skipped: skipped,
                      resumable: resumable,
                      downloadFailed: downloadFailures.length,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _tabsRow(
    McColors c,
    int failedCount, {
    required VoidCallback? onRetry,
    required VoidCallback? onCopy,
    required VoidCallback? onClear,
  }) {
    final tabItems = <Widget>[
      _tabChip(c, 'failed', '翻译失败', count: failedCount),
      _tabChip(c, 'log', '应用日志'),
      _tabChip(c, 'progress', '进度快照'),
      _tabChip(c, 'download', '下载失败'),
    ];
    final actions = Wrap(
      spacing: 8,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        OutlinedButton.icon(
          key: const Key('failure_retry'),
          onPressed: onRetry,
          icon: Icon(_retrying ? Icons.hourglass_top : Icons.replay, size: 15),
          label: Text(_retrying ? '重试中…' : '重试可重试项'),
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 12),
            foregroundColor: c.grass,
            side: BorderSide(color: c.grass.withValues(alpha: 0.22)),
            backgroundColor: c.grass.withValues(alpha: 0.08),
            textStyle: const TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        TextButton.icon(
          onPressed: onCopy,
          icon: const Icon(Icons.copy_outlined, size: 15),
          label: const Text('复制失败清单'),
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            foregroundColor: c.text2,
            textStyle: const TextStyle(fontSize: 11.5),
          ),
        ),
        TextButton(
          onPressed: onClear,
          style: TextButton.styleFrom(
            minimumSize: const Size(0, 32),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            foregroundColor: c.text2,
            textStyle: const TextStyle(fontSize: 11.5),
          ),
          child: const Text('清空'),
        ),
      ],
    );
    final tabStrip = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: tabItems),
    );
    return LayoutBuilder(
      builder: (context, cons) {
        if (cons.maxWidth >= 820) {
          return Row(
            children: [
              Expanded(child: tabStrip),
              const SizedBox(width: 12),
              actions,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            tabStrip,
            const SizedBox(height: 8),
            Align(alignment: Alignment.centerLeft, child: actions),
          ],
        );
      },
    );
  }

  Widget _tabChip(McColors c, String id, String label, {int? count}) {
    final selected = _tab == id;
    final fg = selected ? c.grass : c.text2;
    final labelWidgets = <InlineSpan>[
      TextSpan(text: label),
      if (count != null) ...[
        const TextSpan(text: ' '),
        TextSpan(
          text: '$count',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: selected ? c.grass : c.muted,
          ),
        ),
      ],
    ];
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: Material(
        color: selected ? c.card : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: () => setState(() => _tab = id),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            height: 32,
            padding: const EdgeInsets.symmetric(horizontal: 13),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: selected ? Border.all(color: c.line2) : null,
            ),
            child: Text.rich(
              TextSpan(
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                  color: fg,
                ),
                children: labelWidgets,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _mainCard(
    McColors c,
    List<FailureEntry> failed,
    List<ProgressSnapshot> progress,
    List<String> appLines,
    List<ProgressSnapshot> downloadFailures, {
    required bool shrink,
  }) {
    final content = <Widget>[];
    if (_tab == 'failed') {
      content.addAll([
        Text(
          '失败队列',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: c.text,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '失败条目自动落盘；重试会把成功译文写入用户词库，不直接重写已经打包的 JAR。',
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
        const SizedBox(height: 12),
        if (failed.isEmpty)
          _emptyState(
            c,
            icon: Icons.check_circle_outline,
            title: '没有失败条目',
            desc: '翻译失败会自动出现在这里，可重试、复制清单或清空。',
          )
        else
          for (final e in failed.take(80)) _failureItem(c, e),
        const SizedBox(height: 4),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: c.grass.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 15, color: c.grass),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '重试只针对有原文的条目；解析、打包失败等需要回到任务中重新运行。',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: c.text2,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
      ]);
    } else if (_tab == 'log') {
      content.addAll([
        Row(
          children: [
            Expanded(
              child: Text(
                '应用日志',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
            ),
            Text(
              '最近 ${appLines.length} 行 · 最新在前',
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '包含运行日志与翻译日志；导出前可只复制需要的片段。',
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
        const SizedBox(height: 12),
        if (appLines.isEmpty)
          _emptyState(
            c,
            icon: Icons.terminal,
            title: '暂无应用日志',
            desc: '使用汉化、安装或下载后，日志会显示在这里。',
          )
        else
          SelectionArea(
            child: Text(
              appLines.join('\n'),
              style: TextStyle(
                fontSize: 11.5,
                height: 1.65,
                color: c.text2,
                fontFamily: 'Consolas',
              ),
            ),
          ),
      ]);
    } else if (_tab == 'progress') {
      content.addAll([
        Row(
          children: [
            Expanded(
              child: Text(
                '任务进度快照',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
            ),
            Text(
              '最近 ${progress.length} 条',
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '任务中断后可从这里确认最后一次进度，必要时回到对应页面重新运行。',
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
        const SizedBox(height: 12),
        if (progress.isEmpty)
          _emptyState(
            c,
            icon: Icons.show_chart,
            title: '暂无任务记录',
            desc: '汉化、安装或下载任务的进度快照会保存在这里。',
          )
        else
          for (final p in progress)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.line2),
              ),
              child: Row(
                children: [
                  McPill(
                    p.status,
                    tone: p.status == 'error'
                        ? McTone.err
                        : p.status == 'done'
                        ? McTone.ok
                        : McTone.neutral,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      p.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 12, color: c.text),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    p.progress == null
                        ? '—'
                        : '${(p.progress! * 100).round()}%',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: c.text2,
                    ),
                  ),
                ],
              ),
            ),
      ]);
    } else {
      content.addAll([
        Row(
          children: [
            Expanded(
              child: Text(
                '下载失败',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
            ),
            Text(
              '${downloadFailures.length} 条',
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '这里汇总任务快照里失败的下载、安装与更新记录。',
          style: TextStyle(fontSize: 11, color: c.muted),
        ),
        const SizedBox(height: 12),
        if (downloadFailures.isEmpty)
          _emptyState(
            c,
            icon: Icons.cloud_done_outlined,
            title: '没有下载失败记录',
            desc: '下载或安装失败时会记录在这里，并同时写入应用日志。',
          )
        else
          for (final p in downloadFailures)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: c.red.withValues(alpha: 0.04),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.red.withValues(alpha: 0.18)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    p.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      color: c.text,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '状态：${p.status}${p.phase == null ? '' : ' · ${p.phase}'}',
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
                ],
              ),
            ),
      ]);
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: shrink
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: content,
            )
          : SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: content,
              ),
            ),
    );
  }

  Widget _failureItem(McColors c, FailureEntry e) {
    final sourceLabel = (e.jarPath == null || e.jarPath!.trim().isEmpty)
        ? '来源：工坊'
        : '来源：工坊 / ${_baseName(e.jarPath!)}';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 11, 12, 9),
      decoration: BoxDecoration(
        color: c.red.withValues(alpha: 0.035),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.red.withValues(alpha: 0.15)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            e.displayKey,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            e.reason.isEmpty ? '翻译失败，已保留原文' : e.reason,
            style: TextStyle(fontSize: 11, color: c.text2, height: 1.35),
          ),
          if (e.source.trim().isNotEmpty) ...[
            const SizedBox(height: 3),
            Text(
              '原文：${e.source}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                decoration: BoxDecoration(
                  color: c.red.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _kindLabel(e.kind),
                  style: TextStyle(
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                    color: c.red,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  sourceLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _emptyState(
    McColors c, {
    required IconData icon,
    required String title,
    required String desc,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 26),
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: c.page.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: c.line2.withValues(alpha: 0.75)),
      ),
      child: Column(
        children: [
          Icon(icon, size: 28, color: c.muted.withValues(alpha: 0.75)),
          const SizedBox(height: 8),
          Text(
            title,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              color: c.text2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            desc,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.45),
          ),
        ],
      ),
    );
  }

  Widget _sideColumn(
    McColors c,
    List<String> appLines, {
    required int errorCount,
    required int retryable,
    required int skipped,
    required int resumable,
    required int downloadFailed,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _overviewCard(
          c,
          errorCount: errorCount,
          retryable: retryable,
          skipped: skipped,
          resumable: resumable,
          downloadFailed: downloadFailed,
        ),
        const SizedBox(height: 14),
        _logPreviewCard(c, appLines),
      ],
    );
  }

  Widget _overviewCard(
    McColors c, {
    required int errorCount,
    required int retryable,
    required int skipped,
    required int resumable,
    required int downloadFailed,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 15, 16, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '诊断概览',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const SizedBox(height: 8),
          _overviewRow(c, '最近错误', '$errorCount 个应用异常'),
          _overviewRow(c, '失败翻译', '$retryable 个可重试 · $skipped 个已跳过'),
          _overviewRow(c, '任务进度快照', '$resumable 个可继续'),
          _overviewRow(c, '下载失败', '$downloadFailed 个', last: true),
          const SizedBox(height: 12),
          SizedBox(
            height: 40,
            child: FilledButton.icon(
              key: const Key('diagnostic_bundle_button'),
              onPressed: _packingBundle ? null : _makeBundle,
              icon: Icon(
                _packingBundle ? Icons.hourglass_top : Icons.archive_outlined,
                size: 16,
              ),
              label: Text(_packingBundle ? '正在打包…' : '一键打包诊断包'),
              style: FilledButton.styleFrom(
                backgroundColor: c.grass,
                foregroundColor: Colors.white,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                textStyle: const TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '自动脱敏日志、失败清单、崩溃日志和实例信息',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
          if (_bundleMsg.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              _bundleMsg,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 10.5,
                color: _bundleOk ? c.grass : c.red,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _overviewRow(
    McColors c,
    String label,
    String value, {
    bool last = false,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 11),
      decoration: last
          ? null
          : BoxDecoration(
              border: Border(
                bottom: BorderSide(color: c.line2.withValues(alpha: 0.7)),
              ),
            ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _logPreviewCard(McColors c, List<String> appLines) {
    final preview = appLines.take(4).toList();
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 15, 16, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '应用日志',
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w700,
              color: c.text,
            ),
          ),
          const SizedBox(height: 10),
          Container(
            height: 100,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFF0F172A),
              borderRadius: BorderRadius.circular(8),
            ),
            child: preview.isEmpty
                ? const Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      '暂无运行日志',
                      style: TextStyle(
                        fontSize: 10.5,
                        color: Color(0xFF94A3B8),
                        fontFamily: 'Consolas',
                      ),
                    ),
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      for (var i = 0; i < preview.length; i++)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            preview[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 10.5,
                              height: 1.2,
                              fontFamily: 'Consolas',
                              color: _logLineColor(i),
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                onPressed: _exportLog,
                icon: const Icon(Icons.download_outlined, size: 14),
                label: const Text('导出当前日志'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  foregroundColor: c.grass,
                  backgroundColor: c.grass.withValues(alpha: 0.08),
                  side: BorderSide(color: c.grass.withValues(alpha: 0.15)),
                  textStyle: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextButton(
                onPressed: () => _openPath(widget.cfg.dataDir),
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                  foregroundColor: c.text2,
                  textStyle: const TextStyle(fontSize: 11.5),
                ),
                child: const Text('打开日志目录'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Color _logLineColor(int index) {
    switch (index % 4) {
      case 0:
        return const Color(0xFF7DD3FC);
      case 1:
        return const Color(0xFFFCD34D);
      case 2:
        return const Color(0xFFCBD5E1);
      default:
        return const Color(0xFF86EFAC);
    }
  }
}
