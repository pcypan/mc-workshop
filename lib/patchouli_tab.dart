/// Patchouli 手册翻译 tab：扫描 mods 目录里 jar 内的 patchouli_books JSON，
/// 翻译 name / description / pages[].text 等显示文本，预览确认后写入
/// zh_cn 条目并重打包 jar（自动备份），保留原 en_us。
library;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/backend_factory.dart' show buildEngine, engineToBackend;
import 'core/cancel_tasks.dart';
import 'core/cancellable_isolate.dart';
import 'core/glossary.dart' show applyGlossary;
import 'core/jar_utils.dart' show restoreBackup;
import 'core/openai_translate.dart' show TranslateCache;
import 'core/patchouli_books.dart';
import 'main.dart' show AppConfig;
import 'preview_dialog.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

typedef _BackendFn = Future<(Map<String, String>, List<String>)> Function(
  Map<String, String>,
);

class PatchouliTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  const PatchouliTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
  });

  @override
  State<PatchouliTab> createState() => _PatchouliTabState();
}

class _PatchouliTabState extends State<PatchouliTab> {
  String _jarPath = '';
  List<PatchouliBookFile> _files = const [];
  Set<String> _bookIds = const {};
  final Set<int> _selected = {}; // 全局 span 序号（fileIndex:spanIndex）
  bool _scanning = false;
  bool _applying = false;
  double? _progress; // 翻译批次实时进度 0~1
  String _status = '选择一个含 Patchouli 手册的 .jar（mods 目录里），开始扫描';

  /// 可取消的后台扫描任务；取消时真 kill isolate。
  CancellableTask<dynamic>? _task;

  bool get _busy => _scanning || _applying;

  Future<void> _pickJar() async {
    final path = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['jar'],
      dialogTitle: '选择含 Patchouli 手册的 mod jar',
    );
    final p = path?.files.single.path;
    if (p == null || p.isEmpty) return;
    setState(() {
      _jarPath = p;
      _files = const [];
      _bookIds = const {};
      _selected.clear();
      _status = '已选择：${p.split(RegExp(r'[\\/]')).last}，点击扫描';
    });
  }

  Future<void> _scan() async {
    if (_jarPath.isEmpty || _busy) return;
    setState(() {
      _scanning = true;
      _status = '后台扫描中…';
    });
    try {
      final task = await scanPatchouliCancellable(_jarPath);
      _task = task;
      final result = await task.future;
      if (!mounted) return;
      setState(() {
        _files = result.files;
        _bookIds = result.bookIds;
        _selected.clear();
        _status = result.files.isEmpty
            ? '未找到 Patchouli 手册：确认 jar 内含 assets/*/patchouli_books/*/en_us/ 结构'
            : '找到 ${result.bookIds.length} 本手册 / ${result.files.length} 个文件 / ${result.totalTexts} 条待译文本';
      });
      widget.onLog(
        'Patchouli 扫描：${result.bookIds.length} 本手册，'
        '${result.files.length} 文件，${result.totalTexts} 条文本',
      );
    } on IsolateCancelled {
      if (mounted) setState(() => _status = '扫描已取消');
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = '扫描失败：$e');
      widget.onWarn('Patchouli 扫描失败：$e');
    } finally {
      _task?.dispose();
      _task = null;
      if (mounted) setState(() => _scanning = false);
    }
  }

  /// 一键：扫描 → 全选 → 直接翻译写回（跳过预览），串成一步。
  Future<void> _oneClickScanAndWrite() async {
    if (_jarPath.isEmpty || _busy) return;
    setState(() {
      _scanning = true;
      _status = '一键：后台扫描中…';
    });
    late final PatchouliScanResult scanResult;
    try {
      final task = await scanPatchouliCancellable(_jarPath);
      _task = task;
      scanResult = await task.future;
    } on IsolateCancelled {
      if (mounted) setState(() => _status = '一键已取消（扫描）');
      _task?.dispose();
      _task = null;
      return;
    } catch (e) {
      if (mounted) setState(() => _status = '扫描失败：$e');
      widget.onWarn('Patchouli 一键扫描失败：$e');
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
      setState(() => _status = '一键完成：未找到 Patchouli 手册');
      return;
    }
    setState(() {
      _files = scanResult.files;
      _bookIds = scanResult.bookIds;
      _selected.clear();
      for (var fi = 0; fi < _files.length; fi++) {
        for (var si = 0; si < _files[fi].spans.length; si++) {
          _selected.add(fi * 100000 + si);
        }
      }
    });
    if (_selectedSpans.isEmpty) {
      setState(() => _status = '一键完成：没有可翻译的手册文本');
      return;
    }
    await _apply(preview: false);
  }

  List<PatchouliText> get _selectedSpans {
    final out = <PatchouliText>[];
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

  /// 送翻译前保护 Patchouli 宏，译后还原；避免 $(l:...) 被 AI 改写。
  Future<Map<String, String>?> _translateSelected() async {
    final spans = _selectedSpans;
    if (spans.isEmpty || !_ensureBackendConfigured()) return null;

    final macroSets = <String, List<String>>{};
    final protected = <String, String>{};
    for (final s in spans) {
      final (safe, macros) = protectPatchouliMacros(s.source);
      protected[s.source] = safe;
      if (macros.isNotEmpty) macroSets[s.source] = macros;
    }
    final flat = <String, String>{
      for (final s in spans) s.source: protected[s.source]!,
    };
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
    // 还原宏：以原文为键取宏列表。
    final restored = <String, String>{};
    translations.forEach((src, zh) {
      final macros = macroSets[src];
      restored[src] = macros == null ? zh : restorePatchouliMacros(zh, macros);
    });
    return restored;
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
          title: 'Patchouli 手册译文预览（可逐条修改）',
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

    // 按原文写回所有对应 span。
    for (final file in _files) {
      for (final span in file.spans) {
        final zh = finalTranslations[span.source];
        if (zh != null && zh.isNotEmpty) span.translation = zh;
      }
    }
    // 新逻辑：原版另存同目录 xxx.jar.disabled（PCL 可识别、可一键还原），
    // 汉化产物就地占用原文件名，不再用独立 patchouli_backups 目录。
    try {
      final result = await applyPatchouliTranslations(
        _files,
        backupMode: widget.cfg.jarBackupMode,
      );
      if (!mounted) return;
      final nothingWritten = result.filesWritten == 0;
      setState(() {
        _status = nothingWritten
            ? '未写回：jar 带签名，已跳过改写（原 jar 未改动）；请改用「资源包」模式导出'
            : '写回完成：${result.filesWritten} 个 zh_cn 条目 / '
                  '${result.textsWritten} 条文本'
                  '${result.backups.isEmpty ? '（未创建备份）' : '（已备份 ${result.backups.length} 个原文件）'}';
        // 一个都没写成时保留勾选，方便用户切到资源包模式后重试。
        if (!nothingWritten) _selected.clear();
      });
      if (!nothingWritten) {
        widget.onLog(
          'Patchouli 写回：${result.textsWritten} 条，'
          '备份 ${result.backups.length} 个',
        );
      }
      if (result.signed) {
        // 签名 jar 现在「一个字节都不改」：旧文案「签名已移除」会误导用户以为写成了。
        widget.onWarn(
          '该 jar 带签名：为避免 Forge 指纹校验触发崩溃，本次**未写回**任何内容'
          '（原 jar 字节未动），请改用「资源包」模式导出',
        );
      }
      // 跳过 / 保留原文的提示可能几十条，只写日志；真正的写回失败仍弹 Toast。
      for (final w in result.warnings) {
        if (w.contains('失败')) {
          widget.onWarn(w);
        } else {
          widget.onLog('⚠ $w');
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = '写回失败：$e');
      widget.onWarn('Patchouli 写回失败：$e');
    } finally {
      if (mounted) {
        setState(() {
          _applying = false;
          _progress = null;
        });
      }
    }
  }

  /// 一键还原：把 xxx.jar.disabled 直接移回原文件（备份被消耗）。
  Future<void> _restoreBackup() async {
    if (_jarPath.isEmpty || _busy) return;
    try {
      final (ok, msg) = restoreBackup(_jarPath);
      if (!mounted) return;
      setState(() => _status = ok ? '已还原：$msg' : '还原失败：$msg');
      if (ok) {
        widget.onLog('Patchouli 还原：$msg');
      } else {
        widget.onWarn('还原失败：$msg');
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = '还原失败：$e');
      widget.onWarn('还原失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final allCount = _files.fold<int>(0, (s, f) => s + f.spans.length);
    final zhCount = _files.where((f) => f.hasZhEntry).length;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Patchouli 手册翻译',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: c.text,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '扫描 mod jar 内 assets/*/patchouli_books/ 的 en_us JSON，翻译书名、分类、'
            '条目与页面文本后写入 zh_cn 条目并重打包；原 en_us 与 jar 均保留备份。'
            r'手册里的 $(l:...) 跳转宏会自动保护。',
            style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5),
          ),
          const SizedBox(height: 12),
          McPanel(
            title: '选择 jar',
            icon: Icons.folder_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _jarPath.isEmpty
                            ? '未选择'
                            : _jarPath.split(RegExp(r'[\\/]')).last,
                        style: TextStyle(fontSize: 11.5, color: c.text),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _busy ? null : _pickJar,
                      icon: const Icon(Icons.folder_open_outlined, size: 14),
                      label: const Text('选择', style: TextStyle(fontSize: 11)),
                    ),
                    const SizedBox(width: 6),
                    FilledButton.icon(
                      onPressed: _jarPath.isEmpty || _busy ? null : _scan,
                      icon: McBusyIcon(
                        busy: _scanning,
                        icon: Icons.search,
                        color: c.onGrass,
                      ),
                      label: const Text('扫描', style: TextStyle(fontSize: 11)),
                    ),
                    const SizedBox(width: 6),
                    FilledButton.icon(
                      onPressed: _jarPath.isEmpty || _busy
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
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        '写回后原 jar 另存为 .disabled（PCL 可识别），可随时还原',
                        style: TextStyle(fontSize: 10.5, color: c.text2),
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: _jarPath.isEmpty || _busy
                          ? null
                          : _restoreBackup,
                      icon: const Icon(Icons.restore, size: 14),
                      label: const Text('一键还原', style: TextStyle(fontSize: 11)),
                    ),
                  ],
                ),
                Text(_status, style: TextStyle(fontSize: 11, color: c.text2)),
                if (_applying && _progress != null) ...[
                  const SizedBox(height: 6),
                  LinearProgressIndicator(
                    value: _progress,
                    minHeight: 6,
                    color: c.grass,
                  ),
                ],
                if (zhCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '注意：$zhCount 个条目已有官方 zh_cn，写回会覆盖它们（原 jar 已存为 .disabled，可一键还原）。',
                      style: TextStyle(fontSize: 10.5, color: c.gold),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (_files.isNotEmpty) ...[
            McPanel(
              title:
                  '手册文本（${_bookIds.length} 本 / ${_files.length} 文件 / $allCount 条）',
              icon: Icons.menu_book_outlined,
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
                        _files[fi].relative +
                            (_files[fi].hasZhEntry ? ' · 已有 zh_cn' : ''),
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: _files[fi].hasZhEntry ? c.gold : c.grassDeep,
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

  Widget _spanRow(McColors c, int fi, int si, PatchouliText span) {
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
        '${span.field} · ${span.location}'
        '${span.translation.isNotEmpty ? ' · 已写回：${span.translation}' : ''}',
        style: TextStyle(fontSize: 10, color: c.muted),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }
}
