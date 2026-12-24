/// 任务书汉化 tab：选一个 BetterQuesting / HQM 的任务书 JSON
/// （通常是 `config/betterquesting/DefaultQuests.json`）→ 抽取任务名/描述 →
/// 走现有翻译后端 → 写回并留 `.bak` 备份。
///
/// 解析与回写规则全在 core/bq_quests.dart，本文件只管交互。
library;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/async_env.dart';
import 'core/backend_factory.dart' show buildEngine, engineToBackend;
import 'core/bq_quests.dart';
import 'core/openai_translate.dart' show TranslateCache;
import 'core/placeholders.dart' show checkTranslationKeepsPlaceholders;
import 'main.dart' show AppConfig;
import 'ui/theme.dart';
import 'ui/widgets.dart';

class BqQuestTab extends StatefulWidget {
  const BqQuestTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  @override
  State<BqQuestTab> createState() => _BqQuestTabState();
}

class _BqQuestTabState extends State<BqQuestTab> {
  String _path = '';
  BqQuestFileScan? _scan;
  BqQuestApplyResult? _result;
  bool _working = false;
  String _status = '选择任务书 JSON（BetterQuesting 的 DefaultQuests.json 或 HQM 任务文件）';

  List<BqQuestText> get _pending =>
      _scan?.texts.where((t) => t.isEmpty).toList() ?? const [];

  bool get _canTranslate => !_working && _pending.isNotEmpty;

  Future<void> _pickFile() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
      dialogTitle: '选择任务书 JSON',
    );
    final p = result?.files.single.path;
    if (p == null || p.isEmpty) return;
    await _load(p);
  }

  Future<void> _load(String path) async {
    try {
      final scan = await runCpuTask(() => scanBqQuestsFile(path));
      if (!mounted) return;
      setState(() {
        _path = path;
        _scan = scan;
        _result = null;
        _status = _statusFor(scan);
      });
      if (!scan.looksLikeQuests) {
        widget.onWarn('这个文件路径不像任务书（expected DefaultQuests.json / hqm）');
      }
    } catch (e) {
      widget.onWarn('读取任务书失败：$e');
    }
  }

  String _statusFor(BqQuestFileScan scan) {
    final total = scan.texts.length;
    if (total == 0) {
      return '没有找到可翻译的任务文案（name / desc / description / title / text）';
    }
    return '识别 $total 条任务文案，其中 ${scan.pendingTexts} 条待翻译';
  }

  Future<void> _translateAndApply() async {
    final scan = _scan;
    if (scan == null || !_canTranslate) return;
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
      // key 用「i#原文」的序号：同一句英文在不同任务里各算一条，译文可能不同。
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
        final t = pending[i];
        final value = tr['$i'];
        if (value == null || value.trim().isEmpty) continue;
        if (checkTranslationKeepsPlaceholders(t.source, value).isNotEmpty) {
          rejected.add('${t.displayPath}（占位符不一致）');
          continue;
        }
        t.translation = value.trim();
      }

      final applyPath = _path;
      final toApply = pending;
      final res = await runCpuTask(
        () => applyBqQuestTextsToFile(applyPath, toApply),
      );
      final scanPath = applyPath;
      final refreshed = await runCpuTask(
        () => scanBqQuestsFile(scanPath),
      );
      if (!mounted) return;
      setState(() {
        _working = false;
        _scan = refreshed;
        _result = res;
        _status = res.changed
            ? '完成：写入 ${res.textsWritten} 条译文，原文件已备份为 .bak'
            : '没有写入任何改动（译文为空或被拒绝）';
      });
      if (res.changed) {
        widget.onLog('任务书汉化：${_path.split(RegExp(r'[\\/]')).last} '
            '写入 ${res.textsWritten} 条');
      }
      for (final reason in [...rejected, ...res.skipped].take(5)) {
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
      widget.onWarn('任务书汉化失败：$e');
    }
  }

  Future<void> _restore() async {
    if (_path.isEmpty || _working) return;
    final (ok, msg) = restoreBqQuestsBackup(_path);
    if (!mounted) return;
    setState(() {
      _status = ok ? '已还原：$msg' : '还原失败：$msg';
    });
    if (ok) {
      await _load(_path);
      widget.onLog('任务书还原：$msg');
    } else {
      widget.onWarn('还原失败：$msg');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final scan = _scan;
    final texts = scan?.texts ?? const <BqQuestText>[];
    final preview = texts.take(80).toList();
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const McPageHead(
            title: '任务书汉化',
            desc: 'BetterQuesting / HQM 的任务名、描述与提示文本（JSON）',
          ),
          const SizedBox(height: 12),
          McPanel(
            title: '选择任务书文件',
            note: '只改 name / desc / title / text 这类文案值，任务 ID、条件、奖励一律不动',
            icon: Icons.menu_book_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _path.isEmpty ? '未选择' : _path.split(RegExp(r'[\\/]')).last,
                        style: TextStyle(fontSize: 11.5, color: c.text),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _working ? null : _pickFile,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label: const Text('选择 JSON'),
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
                          _working ? '翻译中…' : '翻译并写回（${_pending.length} 条）'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _path.isEmpty || _working ? null : _restore,
                      icon: const Icon(Icons.restore, size: 18),
                      label: const Text('还原原版'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          if (_result != null) ...[
            const SizedBox(height: 12),
            McPanel(
              title: '上次写入结果',
              icon: Icons.check_circle_outline,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '写入 ${_result!.textsWritten} 条；跳过 ${_result!.skipped.length} 条',
                    style: TextStyle(fontSize: 11.5, color: c.text),
                  ),
                  if (_result!.backupPath != null)
                    Text('备份：${_result!.backupPath}',
                        style: TextStyle(fontSize: 11, color: c.muted)),
                  for (final r in _result!.skipped.take(5))
                    Text('· $r', style: TextStyle(fontSize: 11, color: c.muted)),
                ],
              ),
            ),
          ],
          if (texts.isNotEmpty) ...[
            const SizedBox(height: 12),
            McPanel(
              title: '任务文案清单（前 ${preview.length} 条）',
              note: '带 JSON 路径与原文；已写入的译文显示在下面',
              icon: Icons.list_alt_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final t in preview)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.displayPath,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: c.muted,
                              fontFamily: 'monospace',
                            ),
                          ),
                          Text(t.source,
                              style: TextStyle(fontSize: 11.5, color: c.text)),
                          if (t.translation.isNotEmpty)
                            Text(t.translation,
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
