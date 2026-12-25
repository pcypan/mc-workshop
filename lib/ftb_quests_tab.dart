/// FTB Quests 翻译 tab：扫描实例 config/ftbquests 下的任务 SNBT，
/// 翻译 title/description 等显示文本，预览确认后写回（原文另存 .disabled，可一键还原）。
library;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/backend_factory.dart' show buildEngine, engineToBackend;
import 'core/cancel_tasks.dart';
import 'core/cancellable_isolate.dart';
import 'core/ftb_quests.dart';
import 'core/glossary.dart' show applyGlossary;
import 'core/jar_utils.dart' show restoreBackup;
import 'core/openai_translate.dart' show TranslateCache;
import 'main.dart' show AppConfig;
import 'preview_dialog.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

typedef _BackendFn = Future<(Map<String, String>, List<String>)> Function(
  Map<String, String>,
);

class FtbQuestsTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  const FtbQuestsTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
  });

  @override
  State<FtbQuestsTab> createState() => _FtbQuestsTabState();
}

class _FtbQuestsTabState extends State<FtbQuestsTab> {
  String _instanceDir = '';
  List<FtbQuestFile> _files = const [];
  final Set<int> _selected = {}; // 全局 span 序号（fileIndex:spanIndex）
  bool _scanning = false;
  bool _applying = false;
  double? _progress; // 翻译批次实时进度 0~1
  String _status = '选择游戏实例目录，扫描 FTB Quests 任务文本';

  /// 可取消的后台扫描任务；取消时真 kill isolate。
  CancellableTask<dynamic>? _task;

  bool get _busy => _scanning || _applying;

  Future<void> _pickDir() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择游戏实例目录（含 config/ftbquests）',
    );
    if (dir == null || dir.isEmpty) return;
    setState(() {
      _instanceDir = dir;
      _files = const [];
      _selected.clear();
      _status = '已选择：$dir，点击扫描';
    });
  }

  Future<void> _scan() async {
    if (_instanceDir.isEmpty || _busy) return;
    setState(() {
      _scanning = true;
      _status = '后台扫描中…';
    });
    try {
      final task = await scanFtbCancellable(_instanceDir);
      _task = task;
      final result = await task.future;
      if (!mounted) return;
      setState(() {
        _files = result.files;
        _selected.clear();
        _status = result.files.isEmpty
            ? '未找到任务文本：确认目录是游戏实例根（含 config/ftbquests/quests）且任务文件为 .snbt'
            : '找到 ${result.files.length} 个文件 / ${result.totalTexts} 条待译文本';
      });
      widget.onLog(
        'FTB Quests 扫描：${result.files.length} 文件，'
        '${result.totalTexts} 条文本',
      );
    } on IsolateCancelled {
      if (mounted) setState(() => _status = '扫描已取消');
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = '扫描失败：$e');
      widget.onWarn('FTB Quests 扫描失败：$e');
    } finally {
      _task?.dispose();
      _task = null;
      if (mounted) setState(() => _scanning = false);
    }
  }

  /// 一键：扫描 → 全选 → 直接翻译写回（跳过预览），串成一步。
  Future<void> _oneClickScanAndWrite() async {
    if (_instanceDir.isEmpty || _busy) return;
    setState(() {
      _scanning = true;
      _status = '一键：后台扫描中…';
    });
    late final FtbQuestScanResult scanResult;
    try {
      final task = await scanFtbCancellable(_instanceDir);
      _task = task;
      scanResult = await task.future;
    } on IsolateCancelled {
      if (mounted) setState(() => _status = '一键已取消（扫描）');
      _task?.dispose();
      _task = null;
      return;
    } catch (e) {
      if (mounted) setState(() => _status = '扫描失败：$e');
      widget.onWarn('FTB Quests 一键扫描失败：$e');
      _task?.dispose();
      _task = null;
      return;
    } finally {
      _task?.dispose();
      _task = null;
      if (mounted) setState(() => _scanning = false);
    }
    if (!mounted) return;
    if (scanResult.files.isEmpty) {
      setState(() => _status = '一键完成：未找到任务文本');
      return;
    }
    // 全部勾选
    setState(() {
      _files = scanResult.files;
      _selected.clear();
      for (var fi = 0; fi < _files.length; fi++) {
        for (var si = 0; si < _files[fi].spans.length; si++) {
          _selected.add(fi * 100000 + si);
        }
      }
    });
    if (_selectedSpans.isEmpty) {
      setState(() => _status = '一键完成：没有可翻译的任务文本');
      return;
    }
    await _apply(preview: false);
  }

  List<FtbTextSpan> get _selectedSpans {
    final out = <FtbTextSpan>[];
    for (var fi = 0; fi < _files.length; fi++) {
      for (var si = 0; si < _files[fi].spans.length; si++) {
        if (_selected.contains(fi * 100000 + si)) {
          out.add(_files[fi].spans[si]);
        }
      }
    }
    return out;
  }

  void _toggleAll(bool? value) {
    setState(() {
      _selected.clear();
      if (value == true) {
        for (var fi = 0; fi < _files.length; fi++) {
          for (var si = 0; si < _files[fi].spans.length; si++) {
            _selected.add(fi * 100000 + si);
          }
        }
      }
    });
  }

  bool _ensureBackendConfigured() {
    final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
    if (!engine.isConfigured) {
      widget.onWarn('后端「${engine.name}」未配置，请先到「设置」填写所需信息');
      return false;
    }
    return true;
  }

  Future<_BackendFn> _buildBackend() async {
    final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
    final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
    return engineToBackend(
      engine,
      widget.cfg.engine,
      cache: cache,
      useCache: widget.cfg.useCache,
      progressCb: (done, total) {
        if (!mounted) return;
        setState(() {
          _status = '翻译中：$done/$total 批';
          _progress = total > 0 ? done / total : null;
        });
      },
    );
  }

  Future<Map<String, String>?> _translateSelected() async {
    final spans = _selectedSpans;
    if (spans.isEmpty || !_ensureBackendConfigured()) return null;
    final flat = <String, String>{for (final s in spans) s.source: s.source};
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

  Future<void> _apply({bool preview = true}) async {
    if (_selectedSpans.isEmpty || _busy) return;
    setState(() {
      _applying = true;
      _progress = null;
      _status = preview ? '生成可编辑预览中…' : '翻译中…';
    });
    final translations = await _translateSelected();
    if (!mounted) return;
    if (translations == null) {
      setState(() => _applying = false);
      return;
    }
    var finalTranslations = translations;
    if (preview) {
      final flat = <String, String>{
        for (final s in _selectedSpans) s.source: s.source,
      };
      final glossary = await widget.cfg.effectiveGlossaryAsync();
      if (!mounted) return;
      final edited = await showDialog<Map<String, String>>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => PreviewDialog(
          title: 'FTB Quests 译文预览（可逐条修改）',
          source: flat,
          translation: translations,
          glossary: glossary,
          confirmLabel: '确认并写回',
          onConfirm: (t) => Navigator.of(ctx).pop(t),
        ),
      );
      if (!mounted) return;
      if (edited == null) {
        setState(() {
          _applying = false;
          _status = '已取消预览，未写入';
        });
        return;
      }
      finalTranslations = edited;
    }

    // 把译文按原文写回对应 span（同一原文可能多处出现，全部写入）。
    for (final file in _files) {
      for (final span in file.spans) {
        final zh = finalTranslations[span.source];
        if (zh != null && zh.isNotEmpty) span.translation = zh;
      }
    }
    try {
      final result = await applyFtbTranslations(_files);
      if (!mounted) return;
      setState(() {
        _status =
            '写回完成：${result.filesWritten} 个文件 / '
            '${result.textsWritten} 条文本'
            '${result.backups.isEmpty ? '（未创建备份）' : '（已备份 ${result.backups.length} 个原文件）'}';
        _selected.clear();
      });
      widget.onLog(
        'FTB Quests 写回：${result.textsWritten} 条，'
        '备份 ${result.backups.length} 个',
      );
      // FTB 的 warnings 只有「写回失败」类真实错误，仍需提示。
      for (final w in result.warnings) {
        widget.onWarn(w);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = '写回失败：$e');
      widget.onWarn('FTB Quests 写回失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _applying = false;
          _progress = null;
        });
      }
    }
  }

  /// 一键还原：把每个任务文件的 xxx.snbt.disabled 直接移回原文件。
  Future<void> _restoreBackup() async {
    if (_files.isEmpty || _busy) return;
    final paths = <String>{for (final f in _files) f.path};
    var okCount = 0;
    final failures = <String>[];
    for (final path in paths) {
      final (ok, msg) = restoreBackup(path);
      if (ok) {
        okCount++;
      } else {
        failures.add('${path.split(RegExp(r'[\\/]')).last}: $msg');
      }
    }
    if (!mounted) return;
    setState(() {
      _status = failures.isEmpty
          ? '已还原 $okCount 个任务文件'
          : '已还原 $okCount 个，${failures.length} 个失败：${failures.first}';
    });
    widget.onLog('FTB Quests 还原：$okCount/${paths.length} 个文件');
    for (final f in failures) {
      widget.onWarn('还原失败：$f');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final allCount = _files.fold<int>(0, (s, f) => s + f.spans.length);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'FTB Quests 任务翻译',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: c.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '扫描游戏实例 config/ftbquests/quests 下的任务文本（title / description 等），'
            '翻译后写回并把原文另存 .disabled（可一键还原）。与 jar 内硬编码扫描互不干扰。',
            style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5),
          ),
          const SizedBox(height: 12),
          McPanel(
            title: '实例目录',
            icon: Icons.folder_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _instanceDir.isEmpty ? '未选择' : _instanceDir,
                        style: TextStyle(fontSize: 11.5, color: c.text),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickDir,
                      icon: const Icon(Icons.folder_open_outlined, size: 14),
                      label: const Text('选择', style: TextStyle(fontSize: 11)),
                    ),
                    const SizedBox(width: 6),
                    FilledButton.icon(
                      onPressed: _instanceDir.isEmpty || _busy ? null : _scan,
                      icon: McBusyIcon(
                        busy: _scanning,
                        icon: Icons.search,
                        color: c.onGrass,
                      ),
                      label: const Text('扫描', style: TextStyle(fontSize: 11)),
                    ),
                    const SizedBox(width: 6),
                    FilledButton.icon(
                      onPressed: _instanceDir.isEmpty || _busy
                          ? null
                          : _oneClickScanAndWrite,
                      icon: const Icon(Icons.bolt, size: 14),
                      label: const Text(
                        '一键扫描并写回',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                    if (_busy && _task != null)
                      TextButton.icon(
                        onPressed: () {
                          _task?.cancel();
                          if (mounted) setState(() => _status = '正在取消…');
                        },
                        icon: const Icon(Icons.stop_circle_outlined, size: 14),
                        label: const Text('取消', style: TextStyle(fontSize: 11)),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(_status, style: TextStyle(fontSize: 11, color: c.text2)),
                if (_applying && _progress != null) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: _progress,
                    minHeight: 6,
                    color: c.grass,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_files.isNotEmpty) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    '写回后原文另存为 .disabled，可一键还原',
                    style: TextStyle(fontSize: 10.5, color: c.text2),
                  ),
                ),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _restoreBackup,
                  icon: const Icon(Icons.restore, size: 14),
                  label: const Text('一键还原', style: TextStyle(fontSize: 11)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            McPanel(
              title: '任务文本（${_files.length} 文件 / $allCount 条）',
              icon: Icons.translate_outlined,
              note: '勾选后翻译，支持预览编辑',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Checkbox(
                        value: _selected.length == allCount && allCount > 0,
                        onChanged: _busy ? null : _toggleAll,
                        activeColor: c.grass,
                      ),
                      const Text('全选', style: TextStyle(fontSize: 11.5)),
                      const Spacer(),
                      Text(
                        '已选 ${_selected.length} 条',
                        style: TextStyle(fontSize: 11, color: c.text2),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _selected.isEmpty || _busy
                            ? null
                            : () => _apply(),
                        icon: const Icon(Icons.visibility_outlined, size: 14),
                        label: const Text(
                          '预览并写回',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                      const SizedBox(width: 6),
                      FilledButton.icon(
                        onPressed: _selected.isEmpty || _busy
                            ? null
                            : () => _apply(preview: false),
                        icon: McBusyIcon(
                          busy: _applying,
                          icon: Icons.translate_outlined,
                          color: c.onGrass,
                        ),
                        label: const Text(
                          '直接翻译写回',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  for (var fi = 0; fi < _files.length; fi++) ...[
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        _files[fi].name,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: c.grassDeep,
                        ),
                      ),
                    ),
                    for (var si = 0; si < _files[fi].spans.length; si++)
                      _spanRow(c, fi, si, _files[fi].spans[si]),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _spanRow(McColors c, int fi, int si, FtbTextSpan span) {
    final key = fi * 100000 + si;
    return ListTile(
      dense: true,
      leading: Checkbox(
        value: _selected.contains(key),
        onChanged: _busy
            ? null
            : (_) => setState(() {
                if (_selected.contains(key)) {
                  _selected.remove(key);
                } else {
                  _selected.add(key);
                }
              }),
        activeColor: c.grass,
      ),
      title: Text(
        span.source,
        style: TextStyle(fontSize: 11.5, color: c.text),
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(
        '字段：${span.field}${span.translation.isNotEmpty ? ' · 已写回：${span.translation}' : ''}',
        style: TextStyle(fontSize: 10, color: c.muted),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
