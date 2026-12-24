/// 脚本汉化 tab：选整合包的 `kubejs/` 目录（或单个脚本文件）→
/// 扫描 `Component.literal` / `Text.of` / `game.setLocalization` 这类
/// 显示文本字面量 → 走现有翻译后端 → 按字面量区间写回，留 `.bak` 备份。
///
/// 抽取与回写规则全在 core/script_localizer.dart，本文件只管交互。
library;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/async_env.dart';
import 'core/backend_factory.dart' show buildEngine, engineToBackend;
import 'core/openai_translate.dart' show TranslateCache;
import 'core/placeholders.dart' show checkTranslationKeepsPlaceholders;
import 'core/script_localizer.dart';
import 'main.dart' show AppConfig;
import 'ui/theme.dart';
import 'ui/widgets.dart';

class ScriptTab extends StatefulWidget {
  const ScriptTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  @override
  State<ScriptTab> createState() => _ScriptTabState();
}

class _ScriptTabState extends State<ScriptTab> {
  String _root = '';
  List<ScriptFileScan> _scans = const [];
  bool _working = false;
  String _status = '选 kubejs/ 目录或单个 .js / .zs 脚本，开始扫描';

  List<ScriptTextHit> get _pending => [
        for (final s in _scans)
          for (final h in s.hits)
            if (h.isEmpty) h,
      ];

  bool get _canTranslate => !_working && _pending.isNotEmpty;

  Future<void> _pickDir() async {
    final dir = await FilePicker.platform.getDirectoryPath(
      dialogTitle: '选择 kubejs 目录（或整合包解包目录）',
    );
    if (dir == null || dir.isEmpty) return;
    _load(dir);
  }

  Future<void> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['js', 'zs'],
      dialogTitle: '选择脚本文件',
    );
    final p = result?.files.single.path;
    if (p == null || p.isEmpty) return;
    _load(p);
  }

  void _load(String path) {
    try {
      final isFile = isScriptPath(path);
      final List<ScriptFileScan> scans;
      if (isFile) {
        final one = scanScriptFile(path);
        scans = [if (one != null && one.hits.isNotEmpty) one];
      } else {
        scans = scanScriptDir(path);
      }
      if (!mounted) return;
      setState(() {
        _root = path;
        _scans = scans;
        _status = _statusFor(scans, path);
      });
      if (scans.isEmpty) {
        widget.onWarn('没有在 $path 里找到可译的脚本文案');
      }
    } catch (e) {
      widget.onWarn('读取脚本失败：$e');
    }
  }

  String _statusFor(List<ScriptFileScan> scans, String path) {
    if (scans.isEmpty) {
      return isScriptPath(path)
          ? '这个脚本里没有可译的显示文本字面量'
          : '目录里没有 kubejs/*.js 或 scripts/*.zs 命中';
    }
    final total = scans.fold<int>(0, (a, s) => a + s.hits.length);
    final pending = scans.fold<int>(0, (a, s) => a + s.pending);
    return '识别 ${scans.length} 个脚本、$total 条字面量，其中 $pending 条待翻译';
  }

  Future<void> _translateAndApply() async {
    if (!_canTranslate) return;
    final engine = buildEngine(widget.cfg.backend, widget.cfg.engine);
    if (!engine.isConfigured) {
      widget.onWarn('后端「${engine.name}」未配置，请先到设置填写');
      return;
    }
    setState(() {
      _working = true;
      _status = '翻译中…';
    });
    try {
      final pending = _pending;
      final req = <String, String>{
        for (var i = 0; i < pending.length; i++) '$i': pending[i].source,
      };
      final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
      final backend = engineToBackend(
        engine,
        widget.cfg.engine,
        cache: cache,
        useCache: widget.cfg.useCache,
      );
      final (tr, warnings) = await backend(req);
      final rejected = <String>[];
      for (var i = 0; i < pending.length; i++) {
        final h = pending[i];
        final value = tr['$i'];
        if (value == null || value.trim().isEmpty) continue;
        if (checkTranslationKeepsPlaceholders(h.source, value).isNotEmpty) {
          rejected.add('${h.location}（占位符不一致）');
          continue;
        }
        h.translation = value.trim();
      }

      var files = 0;
      var texts = 0;
      final skipped = <String>[];
      // 快照一遍待写回清单：写回期间循环体 await，避免边改边遍历。
      final toApply = List.of(_scans);
      for (final scan in toApply) {
        final scriptPath = scan.path;
        final hits = scan.hits;
        final res = await runCpuTask(
          () => applyScriptTextsToFile(scriptPath, hits),
        );
        files += res.filesWritten;
        texts += res.textsWritten;
        skipped.addAll(res.skipped);
      }
      // 写回后重扫，清单展示最新状态。
      _load(_root);
      if (!mounted) return;
      setState(() {
        _working = false;
        _status = files > 0
            ? '完成：写入 $texts 条译文（$files 个脚本），原文件已备份为 .bak'
            : '没有写入任何改动（译文为空或被拒绝）';
      });
      if (files > 0) {
        widget.onLog('脚本汉化：$texts 条 / $files 个文件');
      }
      for (final reason in [...rejected, ...skipped].take(5)) {
        widget.onWarn('跳过 $reason');
      }
      for (final w in warnings.take(5)) {
        widget.onWarn(w);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _status = '汉化失败：$e';
      });
      widget.onWarn('脚本汉化失败：$e');
    }
  }

  void _restore() {
    if (_root.isEmpty || _working) return;
    var ok = 0;
    var fail = 0;
    for (final scan in _scans) {
      final (done, _) = restoreScriptBackup(scan.path);
      if (done) {
        ok++;
      } else {
        fail++;
      }
    }
    if (ok > 0) {
      _load(_root);
      widget.onLog('脚本还原：$ok 个文件');
    }
    setState(() {
      _status = ok == 0 ? '还原失败：没有可用的 .bak 备份' : '已还原 $ok 个脚本${fail > 0 ? '，$fail 个无备份' : ''}';
    });
    if (ok == 0) widget.onWarn('还原失败：没有可用的 .bak 备份');
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final pending = _pending;
    final preview = [
      for (final s in _scans)
        for (final h in s.hits) h,
    ].take(80).toList();
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const McPageHead(
            title: '脚本汉化',
            desc: 'KubeJS (.js) / CraftTweaker (.zs) 里的提示文本，按字面量区间替换',
          ),
          const SizedBox(height: 12),
          McPanel(
            title: '选择脚本范围',
            note: '只改显示文本方法的字面量；资源 id、lang key、配方名、注释一律不动',
            icon: Icons.code_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _root.isEmpty ? '未选择' : _root,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: c.text),
                      ),
                    ),
                    const SizedBox(width: 8),
                    OutlinedButton.icon(
                      onPressed: _working ? null : _pickFile,
                      icon: const Icon(Icons.description_outlined, size: 18),
                      label: const Text('选脚本'),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      onPressed: _working ? null : _pickDir,
                      icon: const Icon(Icons.folder_open, size: 18),
                      label: const Text('选目录'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(_status,
                    style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.5)),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _canTranslate ? _translateAndApply : null,
                      icon: _working
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.translate, size: 18),
                      label: Text(
                          _working ? '翻译中…' : '翻译并写回（${pending.length} 条）'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _root.isEmpty || _working ? null : _restore,
                      icon: const Icon(Icons.restore, size: 18),
                      label: const Text('还原原版'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (preview.isNotEmpty) ...[
            const SizedBox(height: 12),
            McPanel(
              title: '字面量清单（前 ${preview.length} 条）',
              note: '显示「方法 @ 行:列」，写回只换引号里的内容',
              icon: Icons.list_alt_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final h in preview)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${h.file.split(RegExp(r'[\\/]')).last}  ${h.location}',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: c.muted,
                              fontFamily: 'monospace',
                            ),
                          ),
                          Text(h.source,
                              style: TextStyle(fontSize: 11.5, color: c.text)),
                          if (h.translation.isNotEmpty)
                            Text(h.translation,
                                style: TextStyle(fontSize: 11.5, color: c.grass)),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
