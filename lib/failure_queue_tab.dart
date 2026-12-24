import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core/backend_factory.dart';
import 'core/context_prompt.dart';
import 'core/openai_translate.dart';
import 'core/diagnostics/translate_diagnostics.dart';
import 'main.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// 失败与诊断页：失败条目集中查看 / 重试回写词库 / 任务进度快照 / 诊断日志。
///
/// 「重试」的语义是把失败原文重新送翻译后端，成功译文写入用户词库；
/// 下次翻译会自动命中，不再重复请求。它不直接改写已经打包的 JAR，
/// 避免二次写包带来备份语义混乱——这是有意的安全边界。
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

  const FailureQueueTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.failureQueue,
    this.onFailuresChanged,
    this.retryBackend,
  });

  @override
  State<FailureQueueTab> createState() => _FailureQueueTabState();
}

class _FailureQueueTabState extends State<FailureQueueTab> {
  late final FailureQueue _queue = widget.failureQueue ??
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

  void _refresh() {
    if (mounted) setState(() {});
    widget.onFailuresChanged?.call();
  }

  Future<void> _retryFailed() async {
    if (_retrying) return;
    final items = _queue.unresolved.where((e) => e.source.trim().isNotEmpty).toList();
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
        final glossary = widget.cfg.warmEffectiveGlossary ??
            await widget.cfg.effectiveGlossaryAsync();
        if (!mounted) return;
        if (glossary.isNotEmpty) {
          promptBuilder = (base, batchKeys) =>
              buildContextPrompt(base, glossary: glossary, batchKeys: batchKeys);
        }
      }
      // 仅默认引擎后端需要读缓存；注入的 retryBackend（测试 / 调用方自带）
      // 不读盘，避免白白加载解析一遍几 MB 的缓存文件。
      final retryCache = widget.retryBackend != null
          ? null
          : await TranslateCache.loadAsync(widget.cfg.cachePath);
      final backend = widget.retryBackend ??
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
      final flat = <String, String>{
        for (final e in items) e.source: e.source,
      };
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
        unawaited(widget.cfg.persistGlossaryInBackground().catchError((
          Object e,
        ) {
          widget.onLog('词库后台保存失败：$e');
        }));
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
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('失败清单已复制')),
      );
    }
  }

  void _clearFailed() {
    _queue.clear();
    widget.onLog('失败队列已清空');
    _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final failed = _queue.unresolved;
    final progress = _progressStore.snapshots();
    final logs = _logSink.recent(limit: 120);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        McPageHead(
          title: '失败与诊断',
          desc: '失败条目会自动落盘；重试会把成功译文写回用户词库，下次翻译直接命中',
          actions: [
            OutlinedButton.icon(
              key: const Key('failure_retry'),
              onPressed: (_retrying || failed.isEmpty) ? null : _retryFailed,
              icon: Icon(_retrying ? Icons.hourglass_top : Icons.replay, size: 15),
              label: Text(_retrying ? '重试中…' : '重试失败项'),
            ),
            OutlinedButton.icon(
              onPressed: failed.isEmpty ? null : _copyFailed,
              icon: const Icon(Icons.copy, size: 15),
              label: const Text('复制'),
            ),
            OutlinedButton.icon(
              onPressed: failed.isEmpty ? null : _clearFailed,
              icon: const Icon(Icons.delete_sweep_outlined, size: 15),
              label: const Text('清空'),
            ),
          ],
        ),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 16, 24, 18),
            children: [
              McPanel(
                title: '失败队列',
                note: '${failed.length} 条未解决 · 自动保存',
                icon: Icons.error_outline,
                padding: const EdgeInsets.all(12),
                child: failed.isEmpty
                    ? Text('（暂无失败条目）', style: TextStyle(fontSize: 12, color: c.muted))
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: failed.take(80).map((e) {
                          return Container(
                            margin: const EdgeInsets.only(bottom: 7),
                            padding: const EdgeInsets.all(9),
                            decoration: BoxDecoration(
                              color: c.card2,
                              borderRadius: BorderRadius.circular(7),
                              border: Border.all(color: c.line2),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    McPill(
                                      e.kind.name,
                                      tone: McTone.err,
                                    ),
                                    const SizedBox(width: 6),
                                    Expanded(
                                      child: Text(
                                        e.displayKey,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: c.text,
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 5),
                                Text(
                                  e.reason,
                                  style: TextStyle(fontSize: 11, color: c.red),
                                ),
                                if (e.source.isNotEmpty) ...[
                                  const SizedBox(height: 3),
                                  Text(
                                    '原文：${e.source}',
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 11, color: c.muted),
                                  ),
                                ],
                              ],
                            ),
                          );
                        }).toList(),
                      ),
              ),
              const SizedBox(height: 14),
              McPanel(
                title: '任务进度快照',
                note: '最近 ${progress.length} 条',
                icon: Icons.show_chart,
                padding: const EdgeInsets.all(12),
                child: progress.isEmpty
                    ? Text('（暂无任务记录）', style: TextStyle(fontSize: 12, color: c.muted))
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: progress.map((p) {
                          final percent = p.progress == null
                              ? '—'
                              : '${(p.progress! * 100).round()}%';
                          return Padding(
                            padding: const EdgeInsets.only(bottom: 6),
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
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    p.label,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(fontSize: 11.5, color: c.text2),
                                  ),
                                ),
                                Text(percent, style: TextStyle(fontSize: 11, color: c.muted)),
                              ],
                            ),
                          );
                        }).toList(),
                      ),
              ),
              const SizedBox(height: 14),
              McPanel(
                title: '诊断日志',
                note: logs.isEmpty ? '暂无' : '最近 ${logs.length} 行',
                icon: Icons.terminal,
                padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
                child: logs.isEmpty
                    ? Text('（暂无日志）', style: TextStyle(fontSize: 12, color: c.muted))
                    : SizedBox(
                        height: 260,
                        child: SelectionArea(
                          child: McLogLines(
                            logs.reversed.join('\n'),
                            expand: true,
                            maxLines: 120,
                          ),
                        ),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
