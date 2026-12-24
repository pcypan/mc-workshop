/// 服务器插件汉化 tab：选一个 Bukkit/Spigot/Paper 插件 jar →
/// 扫 plugin.yml / config.yml / messages*.yml 里的英文文案 →
/// 走现有翻译后端 → 原地写回并留 `xxx.jar.disabled` 备份。
///
/// 解析与回写规则全在 core/server_plugin_l10n.dart，本文件只管交互。
library;

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/async_env.dart';
import 'core/backend_factory.dart' show buildEngine, engineToBackend;
import 'core/jar_utils.dart' show restoreBackup;
import 'core/openai_translate.dart' show TranslateCache;
import 'core/placeholders.dart' show checkTranslationKeepsPlaceholders;
import 'core/server_plugin_l10n.dart';
import 'main.dart' show AppConfig;
import 'ui/theme.dart';
import 'ui/widgets.dart';

class ServerPluginTab extends StatefulWidget {
  const ServerPluginTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  @override
  State<ServerPluginTab> createState() => _ServerPluginTabState();
}

class _ServerPluginTabState extends State<ServerPluginTab> {
  String _jarPath = '';
  ServerPluginJarScan? _scan;
  ServerPluginApplyResult? _result;
  bool _working = false;
  String _status = '选择一个服务器插件 jar（Bukkit/Spigot/Paper 插件），开始扫描';

  List<ServerPluginText> get _pending =>
      _scan?.scan.texts.where((t) => t.isEmpty).toList() ?? const [];

  bool get _canTranslate => !_working && _pending.isNotEmpty;

  Future<void> _pickJar() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['jar'],
      dialogTitle: '选择服务器插件 jar',
    );
    final p = result?.files.single.path;
    if (p == null || p.isEmpty) return;
    await _loadJar(p);
  }

  Future<void> _loadJar(String path) async {
    try {
      final scan = await runCpuTask(() => scanServerPluginJar(path));
      if (!mounted) return;
      setState(() {
        _jarPath = path;
        _scan = scan;
        _result = null;
        _status = _statusFor(scan);
      });
      if (!scan.looksLikePlugin) {
        widget.onWarn('这个 jar 根目录没有 plugin.yml，可能不是服务器插件');
      }
    } catch (e) {
      widget.onWarn('读取插件 jar 失败：$e');
    }
  }

  String _statusFor(ServerPluginJarScan scan) {
    final total = scan.scan.totalTexts;
    if (total == 0) {
      return scan.files.isEmpty
          ? '没找到插件文案文件（plugin.yml / config.yml / messages*.yml）'
          : '找到了 ${scan.files.length} 个配置文件，但没有可翻译的英文文案';
    }
    return '识别 ${scan.files.length} 个文件、$total 条文案，'
        '其中 ${scan.scan.pendingTexts} 条待翻译';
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
      // key 用「文件#行号」保证唯一：同一个英文串出现在不同位置各算一条。
      final req = <String, String>{
        for (final t in pending) '${t.file}#${t.line}': t.source,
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
      for (final t in pending) {
        final key = '${t.file}#${t.line}';
        final value = tr[key];
        if (value == null || value.trim().isEmpty) continue;
        // 占位符/颜色码保护：不一致就留英文，绝不写坏服务端提示。
        if (checkTranslationKeepsPlaceholders(t.source, value).isNotEmpty) {
          rejected.add('${t.path}（占位符不一致）');
          continue;
        }
        t.translation = value.trim();
      }

      // 回写 jar 需要整包解压→替换→重压缩，放后台 isolate，主线程只收结果。
      final applyPath = _jarPath;
      final toApply = pending;
      final res = await runCpuTask(
        () => applyServerPluginTextsToJar(applyPath, toApply),
      );
      final scanPath = applyPath;
      final refreshed = await runCpuTask(
        () => scanServerPluginJar(scanPath),
      );
      if (!mounted) return;
      setState(() {
        _working = false;
        _scan = refreshed;
        _result = res;
        _status = res.changed
            ? '完成：写入 ${res.textsWritten} 条译文（${res.filesWritten} 个文件），'
                '原 jar 已备份为 .disabled'
            : '没有写入任何改动（译文为空或被拒绝）';
      });
      if (res.changed) {
        widget.onLog('服务器插件汉化：${_jarPath.split(RegExp(r'[\\/]')).last} '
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
      widget.onWarn('服务器插件汉化失败：$e');
    }
  }

  Future<void> _restore() async {
    if (_jarPath.isEmpty || _working) return;
    try {
      final (ok, msg) = restoreBackup(_jarPath);
      if (!mounted) return;
      setState(() {
        _status = ok ? '已还原：$msg' : '还原失败：$msg';
      });
      if (ok) {
        await _loadJar(_jarPath);
        widget.onLog('服务器插件还原：$msg');
      } else {
        widget.onWarn('还原失败：$msg');
      }
    } catch (e) {
      widget.onWarn('还原失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final scan = _scan;
    final texts = scan?.scan.texts ?? const <ServerPluginText>[];
    final preview = texts.take(80).toList();
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const McPageHead(
            title: '服务器插件汉化',
            desc: 'plugin.yml / bungee.yml / velocity-plugin.json 描述 + 命令、权限说明 + config、messages 提示文案',
          ),
          const SizedBox(height: 12),
          McPanel(
            title: '选择插件 jar',
            note: '只改 YAML 里的文案值，技术键（material、路径、命令语法）一律不碰',
            icon: Icons.extension_outlined,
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
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _working ? null : _pickJar,
                      icon: const Icon(Icons.upload_file, size: 18),
                      label: const Text('选择 jar'),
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
                      label: Text(_working
                          ? '翻译中…'
                          : '翻译并写回（${_pending.length} 条）'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _jarPath.isEmpty || _working ? null : _restore,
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
                    '写入 ${_result!.textsWritten} 条 / ${_result!.filesWritten} 个文件；'
                    '跳过 ${_result!.skipped.length} 条',
                    style: TextStyle(fontSize: 11.5, color: c.text),
                  ),
                  if (_result!.backupPath != null)
                    Text(
                      '备份：${_result!.backupPath}',
                      style: TextStyle(fontSize: 11, color: c.muted),
                    ),
                  for (final r in _result!.skipped.take(5))
                    Text('· $r', style: TextStyle(fontSize: 11, color: c.muted)),
                ],
              ),
            ),
          ],
          if (texts.isNotEmpty) ...[
            const SizedBox(height: 12),
            McPanel(
              title: '文案清单（前 ${preview.length} 条）',
              note: '带路径与原文；已写入的译文会显示在下面',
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
                            '${t.file}:${t.line}  ${t.path}',
                            style: TextStyle(
                              fontSize: 10.5,
                              color: c.muted,
                              fontFamily: 'monospace',
                            ),
                          ),
                          Text(
                            t.source,
                            style: TextStyle(fontSize: 11.5, color: c.text),
                          ),
                          if (t.translation.isNotEmpty)
                            Text(
                              t.translation,
                              style: TextStyle(fontSize: 11.5, color: c.grass),
                            ),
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
