import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../core/backend_factory.dart';
import '../core/cancel_tasks.dart';
import '../core/cancellable_isolate.dart';
import '../core/glossary.dart' show applyGlossary;
import '../core/hardcoded_scan.dart';
import '../core/jar_utils.dart' show restoreHardcodedBackup;
import '../core/openai_translate.dart' show TranslateCache;
import '../core/stats/stats.dart';
import '../main.dart';
import 'preview_dialog.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

typedef _BackendFn =
    Future<(Map<String, String>, List<String>)> Function(Map<String, String>);

/// 硬编码英文 tab：扫描 jar 内语言文件之外的英文显示文本，勾选后翻译回写。
///
/// 重活（zip 解析、JSON 递归、zip 重编码）全部放进 Isolate，主线程只负责
/// 交互与网络翻译；Java .class 常量池命中项只做报告，不参与自动写回。
class HardcodedTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  const HardcodedTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
  });

  @override
  State<HardcodedTab> createState() => _HardcodedTabState();
}

class _HardcodedTabState extends State<HardcodedTab> {
  String? _jarPath;
  List<HardcodedHit> _hits = [];

  /// 分组后的列表：String = 文件标题，HardcodedHit = 条目
  List<Object> _rows = [];
  final Set<String> _selected = {};
  bool _scanning = false;
  bool _applying = false;
  bool _scanScripts = true;
  bool _scanModMeta = true;
  bool _scanSnbt = true;
  bool _scanClassConstants = true;
  String _status = '选择一个 .jar 开始扫描';

  /// 翻译/写回的实时进度（0~1，null 表示无进度可显示）。
  double? _progress;

  /// 可取消的后台任务句柄（扫描/回写）；取消时真 kill isolate。
  CancellableTask<dynamic>? _task;

  bool get _busy => _scanning || _applying;

  @override
  void initState() {
    super.initState();
    // 与单文件 tab 联动：优先用本 tab 上次选择的 jar，否则用主流程的 jar
    final preferred = widget.cfg.lastHardcodedJarPath.isNotEmpty
        ? widget.cfg.lastHardcodedJarPath
        : widget.cfg.lastJarPath;
    if (preferred.isNotEmpty && File(preferred).existsSync()) {
      _jarPath = preferred;
      _status = '已带入 ${preferred.split(Platform.pathSeparator).last}，点击扫描';
    }
  }

  Future<void> _pickJar() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择要扫描硬编码英文的 .jar',
      type: FileType.custom,
      allowedExtensions: ['jar'],
    );
    if (result != null && result.files.single.path != null) {
      final path = result.files.single.path!;
      setState(() {
        _jarPath = path;
        _hits = [];
        _rows = [];
        _selected.clear();
        _status = '已选择：${path.split(Platform.pathSeparator).last}';
      });
      widget.cfg.lastHardcodedJarPath = path;
      widget.cfg.saveConfig();
    }
  }

  HardcodedScanOptions get _options => HardcodedScanOptions()
    ..scanScripts = _scanScripts
    ..scanModMeta = _scanModMeta
    ..scanSnbt = _scanSnbt
    ..scanClassConstants = _scanClassConstants;

  List<Object> _buildRows(List<HardcodedHit> hits) {
    final rows = <Object>[];
    String? last;
    for (final h in hits) {
      if (h.jarEntry != last) {
        rows.add(h.jarEntry);
        last = h.jarEntry;
      }
      rows.add(h);
    }
    return rows;
  }

  Future<void> _scan() async {
    if (_jarPath == null || _busy) return;
    final path = _jarPath!;
    final options = _options;
    setState(() {
      _scanning = true;
      _status = '扫描中（后台线程）…';
      _progress = null;
    });
    try {
      final task = await scanHardcodedCancellable(path, options);
      _task = task;
      final result = await task.future;
      if (!mounted) return;
      setState(() {
        _hits = result.hits;
        _rows = _buildRows(result.hits);
        _selected.clear();
        // 默认勾选可回写项，跳过用户此前手动忽略的误报
        for (final h in result.hits) {
          if (!h.canRewrite) continue;
          if (widget.cfg.ignoredHardcoded.contains(h.ignoreKey)) continue;
          _selected.add(h.id);
        }
        _status = result.msg;
        _scanning = false;
      });
      widget.onLog('硬编码扫描：${result.msg}');
      for (final w in result.warns) {
        widget.onWarn(w);
      }
    } on IsolateCancelled {
      if (mounted) setState(() => _status = '扫描已取消');
    } catch (e) {
      if (mounted) {
        setState(() {
          _status = '扫描失败：$e';
          _scanning = false;
        });
      }
      widget.onWarn('硬编码扫描失败：$e');
    } finally {
      _task?.dispose();
      _task = null;
      if (mounted && _scanning) setState(() => _scanning = false);
    }
  }

  List<HardcodedHit> get _selectedHits =>
      _hits.where((h) => h.canRewrite && _selected.contains(h.id)).toList();

  void _toggleAll(bool value) {
    // 全选/全不选只改本次状态，不动持久化的忽略清单
    setState(() {
      _selected.clear();
      if (value) {
        for (final h in _hits) {
          if (h.canRewrite) _selected.add(h.id);
        }
      }
    });
  }

  void _toggleOne(HardcodedHit h, bool value) {
    setState(() {
      if (value) {
        _selected.add(h.id);
        widget.cfg.ignoredHardcoded.remove(h.ignoreKey);
      } else {
        _selected.remove(h.id);
        // 单项取消 = 记住为误报，下次扫描不再默认勾选
        widget.cfg.ignoredHardcoded.add(h.ignoreKey);
      }
      widget.cfg.saveConfig();
    });
  }

  void _clearIgnored() {
    setState(() {
      widget.cfg.ignoredHardcoded.clear();
      widget.cfg.saveConfig();
    });
    widget.onLog('已清空硬编码忽略清单');
  }

  /// 组装翻译后端（与单文件 tab 保持一致）
  Future<_BackendFn> _buildBackend() async {
    final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
    final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
    return engineToBackend(
      engine,
      widget.cfg.engine,
      cache: cache,
      useCache: widget.cfg.useCache,
      progressCb: (done, total) {
        if (mounted) {
          setState(() {
            _status = '翻译中：$done/$total 批';
            _progress = total <= 0 ? null : (done / total).clamp(0.0, 1.0);
          });
        }
      },
    );
  }

  bool _ensureBackendConfigured() {
    final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
    if (!engine.isConfigured) {
      widget.onWarn('后端「${engine.name}」未配置，请先到「设置」填写所需信息');
      return false;
    }
    return true;
  }

  /// 翻译选中项，返回 {英文原文: 译文}。仅调用网络/缓存，不碰磁盘重活。
  Future<Map<String, String>?> _translateSelected() async {
    final hits = _selectedHits;
    if (hits.isEmpty || !_ensureBackendConfigured()) return null;
    final flat = <String, String>{for (final h in hits) h.source: h.source};
    final (prefilled, remaining) = applyGlossary(
      flat,
      await widget.cfg.effectiveGlossaryAsync(),
    );
    final translations = <String, String>{...prefilled};
    if (remaining.isNotEmpty) {
      try {
        final backend = await _buildBackend();
        final (tr, warns) = await backend(remaining);
        translations.addAll(tr);
        for (final w in warns) {
          widget.onWarn(w);
        }
      } catch (e) {
        widget.onWarn('翻译失败：$e');
        return null;
      }
    }
    return translations;
  }

  /// 预览并编辑译文；确认后直接写回。取消则什么都不做。
  Future<void> _preview() async {
    if (_jarPath == null || _selectedHits.isEmpty || _busy) return;
    setState(() {
      _applying = true;
      _status = '生成可编辑预览中…';
    });
    final flat = <String, String>{
      for (final h in _selectedHits) h.source: h.source,
    };
    final translations = await _translateSelected();
    if (!mounted) return;
    if (translations == null) {
      setState(() => _applying = false);
      return;
    }
    final glossary = await widget.cfg.effectiveGlossaryAsync();
    if (!mounted) return;
    final edited = await showDialog<Map<String, String>>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PreviewDialog(
        title: '硬编码译文预览（可逐条修改）',
        source: flat,
        translation: translations,
        glossary: glossary,
        confirmLabel: '确认并写回',
        onConfirm: (finalTranslations) =>
            Navigator.of(ctx).pop(finalTranslations),
      ),
    );
    if (edited == null) {
      if (mounted) {
        setState(() {
          _applying = false;
          _status = '已取消预览，未写入';
        });
      }
      return;
    }
    if (!mounted) return;
    await _writeBack(edited);
  }

  /// 一键翻译并写回（跳过人工编辑）
  Future<void> _apply() async {
    if (_jarPath == null || _selectedHits.isEmpty || _busy) return;
    setState(() {
      _applying = true;
      _status = '翻译中…';
      _progress = 0;
    });
    final translations = await _translateSelected();
    if (translations == null) {
      if (mounted) {
        setState(() {
          _applying = false;
          _progress = null;
        });
      }
      return;
    }
    if (!mounted) return;
    await _writeBack(translations);
  }

  /// 一键：扫描 → 自动勾选可回写项 → 翻译并写回，串成一步。
  /// 扫描本身已默认勾选所有可回写项，因此扫描完成后直接接 [_apply]。
  Future<void> _oneClickScanAndApply() async {
    if (_jarPath == null || _busy) return;
    final path = _jarPath!;
    final options = _options;
    setState(() {
      _scanning = true;
      _status = '一键：正在扫描（后台线程）…';
      _progress = 0;
    });
    HardcodedScanResult scanResult;
    try {
      final task = await scanHardcodedCancellable(path, options);
      _task = task;
      scanResult = await task.future;
    } on IsolateCancelled {
      if (mounted) {
        setState(() {
          _scanning = false;
          _status = '一键已取消（扫描）';
          _progress = null;
        });
      }
      _task?.dispose();
      _task = null;
      return;
    } catch (e) {
      if (mounted) {
        setState(() {
          _scanning = false;
          _status = '扫描失败：$e';
          _progress = null;
        });
      }
      widget.onWarn('一键扫描失败：$e');
      _task?.dispose();
      _task = null;
      return;
    }
    _task?.dispose();
    _task = null;
    if (!mounted) return;
    setState(() {
      _hits = scanResult.hits;
      _rows = _buildRows(scanResult.hits);
      _selected.clear();
      for (final h in scanResult.hits) {
        if (!h.canRewrite) continue;
        if (widget.cfg.ignoredHardcoded.contains(h.ignoreKey)) continue;
        _selected.add(h.id);
      }
      _scanning = false;
      _progress = null;
    });
    if (_selectedHits.isEmpty) {
      setState(() => _status = '一键完成：没有可回写的硬编码英文');
      widget.onLog('一键硬编码：无可回写条目');
      return;
    }
    if (!_ensureBackendConfigured()) return;
    await _apply();
  }

  /// 把译文放进 Isolate 完成「解压 → 保真替换 → 重编码 → 写盘」。
  Future<void> _writeBack(Map<String, String> translations) async {
    final path = _jarPath!;
    final hits = _selectedHits;
    final jarName = path.split(Platform.pathSeparator).last;
    final stopwatch = Stopwatch()..start();
    final messenger = ScaffoldMessenger.of(context); // 第一个 await 前捕获
    final glossary = await widget.cfg.effectiveGlossaryAsync();
    setState(() {
      _applying = true;
      _status = '写入 jar 中（后台线程）…';
      _progress = null; // 回写无细分进度，用不确定态，不伪造百分比
    });
    HardcodedApplyResult result;
    try {
      final task = await applyHardcodedCancellable(
        path,
        hits,
        translations,
        glossary: glossary,
        preview: false,
        createBackup: true,
      );
      _task = task;
      result = await task.future;
    } on IsolateCancelled {
      if (mounted) {
        setState(() {
          _applying = false;
          _status = '回写已取消';
          _progress = null;
        });
      }
      _task?.dispose();
      _task = null;
      messenger.showSnackBar(const SnackBar(content: Text('已取消回写')));
      return;
    } catch (e) {
      if (mounted) {
        setState(() {
          _applying = false;
          _status = '回写失败：$e';
          _progress = null;
        });
      }
      widget.onWarn('硬编码汉化失败：$e');
      _task?.dispose();
      _task = null;
      return;
    }
    _task?.dispose();
    _task = null;
    stopwatch.stop();
    if (!mounted) return;
    setState(() {
      _applying = false;
      _status = result.msg;
      _progress = null;
    });
    if (!result.ok) {
      widget.onWarn(result.msg);
      return;
    }
    widget.onLog('硬编码汉化：$jarName → ${result.msg}');
    if (result.backupPath != null) {
      widget.onLog('原版已存为禁用文件（PCL 可切换）：${result.backupPath}');
    }
    // 签名 jar 现在在 applyHardcodedRewrites 入口就被拦下（ok=false），
    // 正常流程走不到这里；万一将来放开，也不能再提示「已移除签名」。
    if (result.signed) {
      widget.onLog('⚠ 原 jar 含签名：已跳过改写（原 jar 字节未动）');
    }
    for (final w in result.warns) {
      widget.onWarn(w);
    }
    StatsStore('${widget.cfg.dataDir}${Platform.pathSeparator}stats.json')
        .record(
          StatsEntry(
            time: DateTime.now(),
            mods: 1,
            keys: result.scanned,
            translated: result.translated,
            glossaryHit: 0,
            durationMs: stopwatch.elapsedMilliseconds,
            source: 'hardcoded',
            detail: jarName,
          ),
        );
    messenger.showSnackBar(SnackBar(content: Text(result.msg)));
    if (result.changes.isNotEmpty) {
      await _showChanges(result);
    }
    // 回写后重新扫描：已汉化的不再命中，仅剩仍未翻译的条目
    if (mounted) await _scan();
  }

  Future<void> _showChanges(HardcodedApplyResult result) async {
    if (!mounted) return;
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(result.preview ? '翻译预览' : '回写结果'),
        content: SizedBox(
          width: 620,
          height: 420,
          child: result.changes.isEmpty
              ? const Center(child: Text('没有可写入的译文'))
              : ListView.separated(
                  itemCount: result.changes.length,
                  separatorBuilder: (_, _) => const Divider(height: 8),
                  itemBuilder: (_, i) {
                    final (entry, field, src, zh) = result.changes[i];
                    return ListTile(
                      dense: true,
                      title: Text(zh),
                      subtitle: Text(
                        '$src\n$entry  ·  $field',
                        style: const TextStyle(fontSize: 11),
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  void _restore() {
    if (_jarPath == null || _busy) return;
    try {
      final (ok, msg) = restoreHardcodedBackup(_jarPath!);
      widget.onLog(msg);
      if (ok) {
        setState(() => _status = '已还原到最初版本，请重新扫描');
        _scan();
      } else {
        widget.onWarn(msg);
      }
    } catch (e) {
      widget.onWarn('还原失败：$e');
    }
  }

  Future<void> _exportList() async {
    if (_hits.isEmpty) return;
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出硬编码英文清单',
      fileName: 'hardcoded_en.txt',
      type: FileType.custom,
      allowedExtensions: ['txt'],
    );
    if (out == null) return;
    final unique = _hits.map((h) => h.source).toSet().length;
    final buf = StringBuffer()
      ..writeln('# MC 模组硬编码英文清单')
      ..writeln('# jar: ${_jarPath ?? ""}')
      ..writeln('# 命中：${_hits.length} 处 / $unique 条去重原文')
      ..writeln(
        '# 仅报告（Java 代码内，需改源码）：'
        '${_hits.where((h) => !h.canRewrite).length} 处',
      )
      ..writeln('# 格式：文件路径 | 字段 | 位置 | 英文原文')
      ..writeln('');
    for (var i = 0; i < _hits.length; i++) {
      final h = _hits[i];
      final mark = !h.canRewrite
          ? '[报告]'
          : (_selected.contains(h.id) ? '[x]' : '[ ]');
      buf.writeln(
        '${i + 1}. $mark ${h.jarEntry} | ${h.field} | '
        '${h.location} | ${h.source}',
      );
    }
    try {
      File(out).writeAsStringSync(buf.toString());
      widget.onLog('已导出硬编码清单：$out');
    } catch (e) {
      widget.onWarn('导出失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final c = McColors.of(context);
    final reportOnly = _hits.where((h) => !h.canRewrite).length;
    final uniqueSource = _hits.map((h) => h.source).toSet().length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 顶部：文件选择 + 扫描
        McToolbar(
          children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : _pickJar,
              icon: const Icon(Icons.folder_open_outlined),
              label: const Text('选择 .jar'),
            ),
            FilledButton.icon(
              onPressed: (_jarPath == null || _busy) ? null : _scan,
              icon: const Icon(Icons.search),
              label: const Text('扫描硬编码英文'),
            ),
            FilledButton.icon(
              onPressed: (_jarPath == null || _busy)
                  ? null
                  : _oneClickScanAndApply,
              icon: const Icon(Icons.bolt),
              label: const Text('一键扫描并写回'),
            ),
            if (_busy && _task != null)
              TextButton.icon(
                onPressed: () {
                  _task?.cancel();
                  if (mounted) setState(() => _status = '正在取消…');
                },
                icon: const Icon(Icons.stop_circle_outlined, size: 16),
                label: const Text('取消'),
              ),
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Text(
                _jarPath ?? '未选择文件',
                overflow: TextOverflow.ellipsis,
                style: McColors.mono.copyWith(fontSize: 11.5, color: c.muted),
              ),
            ),
          ],
        ),
        // 扫描范围 chip + 统计
        McToolbar(
          children: [
            const McT('扫描范围'),
            McChip(
              label: '脚本字面量',
              selected: _scanScripts,
              onTap: _busy
                  ? null
                  : () => setState(() => _scanScripts = !_scanScripts),
            ),
            McChip(
              label: 'mod 元数据',
              selected: _scanModMeta,
              onTap: _busy
                  ? null
                  : () => setState(() => _scanModMeta = !_scanModMeta),
            ),
            McChip(
              label: 'SNBT',
              selected: _scanSnbt,
              onTap: _busy
                  ? null
                  : () => setState(() => _scanSnbt = !_scanSnbt),
            ),
            McChip(
              label: 'Java 代码（仅报告）',
              selected: _scanClassConstants,
              onTap: _busy
                  ? null
                  : () => setState(
                      () => _scanClassConstants = !_scanClassConstants,
                    ),
            ),
            TextButton(
              onPressed: _hits.isEmpty ? null : () => _toggleAll(true),
              child: const Text('全选'),
            ),
            TextButton(
              onPressed: _hits.isEmpty ? null : () => _toggleAll(false),
              child: const Text('全不选'),
            ),
            McT(
              '命中 ${_hits.length} 处'
              '${reportOnly > 0 ? '（其中 $reportOnly 处仅报告）' : ''}'
              ' · 去重原文 $uniqueSource 条'
              ' · 已勾选 ${_selected.length} 处'
              ' · 已忽略 ${widget.cfg.ignoredHardcoded.length} 项',
            ),
          ],
        ),
        // 命中列表（按 jar 内文件分组）
        Expanded(
          child: _hits.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _busy
                            ? Icons.hourglass_top
                            : Icons.find_in_page_outlined,
                        size: 48,
                        color: scheme.outline,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        _status,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: scheme.outline),
                      ),
                      if (_busy) ...[
                        const SizedBox(height: 16),
                        const SizedBox(
                          width: 200,
                          child: LinearProgressIndicator(),
                        ),
                      ],
                    ],
                  ),
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // 有结果时也在顶部就地显示实时进度条（写回/翻译阶段）。
                    if (_busy && _progress != null)
                      LinearProgressIndicator(
                        value: _progress!.clamp(0.0, 1.0),
                        minHeight: 6,
                        color: c.grass,
                      ),
                    Expanded(
                      child: ListView.builder(
                  itemCount: _rows.length,
                  itemBuilder: (_, i) {
                    final row = _rows[i];
                    if (row is String) {
                      final count = _hits
                          .where((h) => h.jarEntry == row)
                          .length;
                      return Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                        color: scheme.surfaceContainerLow,
                        child: Row(
                          children: [
                            const Icon(
                              Icons.insert_drive_file_outlined,
                              size: 14,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                row,
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            Text(
                              '$count 处',
                              style: const TextStyle(fontSize: 11),
                            ),
                          ],
                        ),
                      );
                    }
                    final h = row as HardcodedHit;
                    if (!h.canRewrite) {
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          Icons.code_outlined,
                          size: 18,
                          color: McColors.of(context).muted,
                        ),
                        title: Text(
                          h.source,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13),
                        ),
                        subtitle: Text(
                          '仅报告 · Java 代码内硬编码，需改源码或反馈作者'
                          '  ·  ${h.jarEntry}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 11),
                        ),
                        trailing: const Chip(
                          label: Text('仅报告', style: TextStyle(fontSize: 10)),
                          visualDensity: VisualDensity.compact,
                        ),
                      );
                    }
                    return CheckboxListTile(
                      dense: true,
                      value: _selected.contains(h.id),
                      onChanged: _busy
                          ? null
                          : (v) => _toggleOne(h, v ?? false),
                      title: Text(
                        h.source,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13),
                      ),
                      subtitle: Text(
                        '${h.field}  ·  ${h.location}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11),
                      ),
                    );
                  },
                      ),
                    ),
                  ],
                ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
          child: McStatusBar(
            items: [
              const McT('扫描对象 '),
              McT(
                _jarPath == null
                    ? '未选择'
                    : _jarPath!.split(Platform.pathSeparator).last,
                bold: true,
                mono: true,
              ),
              const McT('|'),
              McT('命中 ${_hits.length} 处 · 已勾选 ${_selected.length} 处'),
              McT(_status),
            ],
            trailing: [
              TextButton.icon(
                onPressed: _hits.isEmpty ? null : _exportList,
                icon: const Icon(Icons.file_download_outlined, size: 15),
                label: const Text('导出清单'),
              ),
              TextButton.icon(
                onPressed: (_busy || _selectedHits.isEmpty) ? null : _preview,
                icon: const Icon(Icons.edit_note_outlined, size: 15),
                label: const Text('预览译文'),
              ),
              TextButton.icon(
                onPressed: (_busy || widget.cfg.ignoredHardcoded.isEmpty)
                    ? null
                    : _clearIgnored,
                icon: const Icon(Icons.visibility_off_outlined, size: 15),
                label: Text('清空忽略(${widget.cfg.ignoredHardcoded.length})'),
              ),
              Tooltip(
                message:
                    '写回前会把未修改的原版另存为 xxx.jar.disabled'
                    '（PCL 中显示为已禁用，可随时切回）；'
                    '该文件只在首次写回时生成，之后不会更新。'
                    '点击将回到最初未修改的 jar，而不是「撤销上一次」',
                child: TextButton.icon(
                  onPressed: (_busy || _jarPath == null) ? null : _restore,
                  icon: const Icon(Icons.restore, size: 15),
                  label: const Text('还原到最初版本'),
                ),
              ),
              FilledButton.icon(
                onPressed: (_busy || _selectedHits.isEmpty) ? null : _apply,
                icon: const Icon(Icons.auto_awesome),
                label: const Text('AI 翻译并写回'),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
