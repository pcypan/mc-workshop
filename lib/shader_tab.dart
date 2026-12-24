/// 光影包汉化 tab：选 shaderpack zip → 扫描 shaders/lang/en_US.lang →
/// 翻译 key=value 文本 → 写出 zh_CN.lang 的汉化光影包。
///
/// 只碰语言文件，不修改任何 GLSL 代码（见 core/shader_localizer.dart 安全边界）。
library;

import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/async_env.dart';
import 'core/backend_factory.dart' show buildEngine, engineToBackend;
import 'core/openai_translate.dart' show TranslateCache;
import 'core/placeholders.dart' show checkTranslationKeepsPlaceholders;
import 'core/shader_localizer.dart';
import 'main.dart' show AppConfig;
import 'ui/theme.dart';
import 'ui/widgets.dart';

class ShaderTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  const ShaderTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
  });

  @override
  State<ShaderTab> createState() => _ShaderTabState();
}

class _ShaderTabState extends State<ShaderTab> {
  String _packPath = '';
  List<int>? _packBytes;
  ShaderLangFile? _lang;
  bool _working = false;
  String _status = '选择光影包 zip（.zip），扫描其设置界面文本';
  String? _outputPath;

  bool get _canTranslate =>
      _lang != null && _lang!.remaining.isNotEmpty && !_working;

  Future<void> _pickPack() async {
    final result = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['zip'],
      dialogTitle: '选择光影包 zip',
    );
    final p = result?.files.single.path;
    if (p == null || p.isEmpty) return;
    try {
      final built = await runCpuTask(() {
        final bytes = File(p).readAsBytesSync();
        return (bytes: bytes, lang: scanShaderLangFromZip(bytes));
      });
      final bytes = built.bytes;
      final lang = built.lang;
      if (!mounted) return;
      setState(() {
        _packPath = p;
        _packBytes = bytes;
        _lang = lang;
        _outputPath = null;
        _status = lang == null
            ? '这个光影包没有 shaders/lang/en_US.lang，无设置文本可汉化'
            : '已识别 ${lang.parsed.flat.length} 条设置文本，'
                '其中 ${lang.prefilled.length} 条已有中文，'
                '${lang.remaining.length} 条待翻译';
      });
      if (lang == null) {
        widget.onWarn('光影包未找到语言文件，未改动任何 GLSL 代码');
      }
    } catch (e) {
      widget.onWarn('读取光影包失败：$e');
    }
  }

  Future<void> _translate() async {
    final bytes = _packBytes;
    final lang = _lang;
    if (bytes == null || lang == null || !_canTranslate) return;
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
      final cache = await TranslateCache.loadAsync(widget.cfg.cachePath);
      final backend = engineToBackend(
        engine,
        widget.cfg.engine,
        cache: cache,
        useCache: widget.cfg.useCache,
      );
      final (tr, warnings) = await backend(lang.remaining);
      // 占位符/格式码保护：不合法译文回退原文。
      final safe = <String, String>{};
      for (final e in tr.entries) {
        final missing = checkTranslationKeepsPlaceholders(
          lang.remaining[e.key] ?? '',
          e.value,
        );
        safe[e.key] = missing.isEmpty ? e.value : (lang.remaining[e.key] ?? '');
      }
      final outBytes = buildLocalizedShaderZip(bytes, lang, safe);
      final dir = File(_packPath).parent.path;
      final name = File(_packPath).uri.pathSegments.last;
      final dot = name.lastIndexOf('.');
      final outPath = '$dir${Platform.pathSeparator}'
          '${name.substring(0, dot)}_汉化${name.substring(dot)}';
      File(outPath).writeAsBytesSync(outBytes);
      if (!mounted) return;
      setState(() {
        _working = false;
        _outputPath = outPath;
        _status = '完成：${safe.length} 条译文，已导出 $outPath';
      });
      widget.onLog('光影包汉化完成：$outPath（原包未改动，GLSL 保持原样）');
      for (final w in warnings) {
        widget.onWarn(w);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _working = false;
        _status = '汉化失败：$e';
      });
      widget.onWarn('光影包汉化失败：$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Scaffold(
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const McPageHead(
            title: '光影包汉化',
            desc: '只翻译设置界面文本，GLSL 代码零改动',
          ),
          const SizedBox(height: 16),
          McPanel(
            title: '选择光影包',
            note: '支持 Modrinth/CurseForge 下载的 .zip 光影包',
            icon: Icons.folder_open,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _working ? null : _pickPack,
                      icon: const Icon(Icons.upload_file),
                      label: const Text('选择光影包 zip'),
                    ),
                    FilledButton.icon(
                      onPressed: _canTranslate ? _translate : null,
                      icon: _working
                          ? const SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.translate),
                      label: Text(_working ? '翻译中…' : '翻译并导出汉化包'),
                    ),
                  ],
                ),
                if (_packPath.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    _packPath,
                    style: TextStyle(fontSize: 12, color: c.text2),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ],
                const SizedBox(height: 8),
                Text(_status, style: TextStyle(fontSize: 13, color: c.text2)),
                if (_outputPath != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    '产物：$_outputPath',
                    style: TextStyle(fontSize: 12, color: c.grass),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          McPanel(
            title: '安全边界',
            note: '为什么只翻译语言文件',
            icon: Icons.shield_outlined,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _bullet(c, '只处理 shaders/lang/en_US.lang 的 key=value 设置文本'),
                _bullet(c, '已有 zh_CN.lang 时自动预填，只翻译缺失条目'),
                _bullet(c, '§ 颜色码等格式符自动保留，不合格译文回退原文'),
                _bullet(c, 'GLSL 源码、#define 宏、//[选项值] 一律不碰，原包不改动'),
                _bullet(c, '产物另存「原包名_汉化.zip」，把原包放进游戏 shaderpacks 目录外保存'),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _bullet(McColors c, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.check_circle_outline, size: 15, color: c.grass),
            const SizedBox(width: 8),
            Expanded(
              child: Text(text, style: TextStyle(fontSize: 12, color: c.text2)),
            ),
          ],
        ),
      );
}
