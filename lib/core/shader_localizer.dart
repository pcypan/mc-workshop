/// 光影包（shaderpack）汉化：只处理 `shaders/lang/en_US.lang` 这类
/// key=value 语言文件，产出同结构的 `zh_CN.lang`。
///
/// 安全边界（重要，改动前先读）：
/// - **绝不触碰 GLSL 源码**：`.frag/.vert/.glsl` 里的 `#define` 宏、
///   `//[0 1 2 ...]` GUI 选项值与代码注释都不是可汉化文本，翻译会破坏光影。
/// - 只读取 `shaders/lang/<locale>.lang`（或 `.json`）；这些是光影设置界面
///   真正显示给玩家的文本，且 Minecraft 原生按 lang 文件名加载。
/// - 已有 zh_CN 时用它预填（同 mod 语言文件的 zh_cn 合并策略），缺失条目才机翻。
/// - 输出走既有 lang_parser 序列化（保留 § 格式码、BOM 语义与换行注入防护）。
library;

import 'dart:io';

import 'package:archive/archive.dart';

import 'lang_parser.dart';

/// 光影包里可汉化的语言文件相对路径模式。
/// 只认 shaders/lang/ 目录下的 en_us/en_US（大小写不敏感）。
final RegExp _enLangPath = RegExp(
  r'^shaders/lang/en_us\.(lang|json)$',
  caseSensitive: false,
);

/// 把 en 语言文件路径换成 zh_CN 同名文件。
String zhLangPath(String enPath) {
  final dot = enPath.lastIndexOf('.');
  final ext = enPath.substring(dot);
  return '${enPath.substring(0, dot).replaceFirst(RegExp(r'en_us$', caseSensitive: false), 'zh_CN')}$ext';
}

/// 扫描结果：一个光影包里找到的英文语言文件。
class ShaderLangFile {
  final String path; // zip 内相对路径或文件夹内相对路径
  final List<int> bytes;
  final ParsedLang parsed;
  final String? existingZhPath;
  final ParsedLang? existingZh;

  const ShaderLangFile({
    required this.path,
    required this.bytes,
    required this.parsed,
    this.existingZhPath,
    this.existingZh,
  });

  /// 需要翻译的键 = 英文有、中文没有或中文值为空。
  Map<String, String> get remaining {
    final zh = existingZh?.flat ?? const <String, String>{};
    return {
      for (final e in parsed.flat.entries)
        if ((zh[e.key] ?? '').trim().isEmpty) e.key: e.value,
    };
  }

  /// 已有中文译文（用于预填，避免重复翻译）。
  Map<String, String> get prefilled {
    final zh = existingZh?.flat ?? const <String, String>{};
    return {
      for (final e in zh.entries)
        if (parsed.flat.containsKey(e.key) && e.value.trim().isNotEmpty)
          e.key: e.value,
    };
  }
}

/// 从 zip 字节里找出光影包语言文件（最多取第一个 en_us）。
/// 找不到返回 null —— 表示该光影包无可汉化文本（不要试图翻译 GLSL）。
ShaderLangFile? scanShaderLangFromZip(List<int> bytes) {
  final archive = ZipDecoder().decodeBytes(bytes);
  final files = <String, List<int>>{};
  for (final f in archive.files) {
    if (f.isFile) {
      final name = f.name.replaceAll('\\', '/');
      final raw = f.content;
      files[name] = raw;
    }
  }
  return _pickLang(files);
}

/// 从文件夹递归找 `shaders/lang/en_us.lang`。
ShaderLangFile? scanShaderLangFromDir(String dirPath) {
  final dir = Directory(dirPath);
  if (!dir.existsSync()) return null;
  final files = <String, List<int>>{};
  for (final f in dir.listSync(recursive: true).whereType<File>()) {
    final rel = f.path
        .replaceAll('\\', '/')
        .substring(dir.path.replaceAll('\\', '/').length)
        .replaceFirst(RegExp(r'^/'), '');
    files[rel] = f.readAsBytesSync();
  }
  return _pickLang(files);
}

ShaderLangFile? _pickLang(Map<String, List<int>> files) {
  String? enPath;
  for (final p in files.keys) {
    if (_enLangPath.hasMatch(p)) {
      enPath = p;
      break;
    }
  }
  if (enPath == null) return null;
  final enBytes = files[enPath]!;
  final parsed = parseLangBytes(enBytes, enPath.endsWith('.json'));
  final zhPath = zhLangPath(enPath);
  ParsedLang? zh;
  final zhBytes = files[zhPath];
  if (zhBytes != null) {
    try {
      zh = parseLangBytes(zhBytes, zhPath.endsWith('.json'));
    } catch (_) {
      // 已有 zh 损坏时忽略，按缺失全量翻译处理。
    }
  }
  return ShaderLangFile(
    path: enPath,
    bytes: enBytes,
    parsed: parsed,
    existingZhPath: zhBytes == null ? null : zhPath,
    existingZh: zh,
  );
}

/// 生成汉化后的光影包 zip：复制原包所有条目，替换/新增 zh_CN 语言文件。
/// [translations] 是 {key: 中文译文}；未给出的键沿用已有中文或英文原文。
List<int> buildLocalizedShaderZip(
  List<int> originalZip,
  ShaderLangFile lang,
  Map<String, String> translations,
) {
  final archive = ZipDecoder().decodeBytes(originalZip);
  final out = Archive();
  final zhPath = zhLangPath(lang.path);
  for (final f in archive.files) {
    final name = f.name.replaceAll('\\', '/');
    if (name == zhPath) continue; // 用新译文替换旧中文文件
    final raw = f.content;
    out.addFile(
      ArchiveFile(name, raw.length, raw),
    );
  }
  final merged = <String, String>{
    for (final e in lang.existingZh?.flat.entries ?? const Iterable.empty())
      e.key: e.value,
    ...translations,
  };
  final zhBytes = serializeLangZh(
    lang.parsed.flat,
    lang.parsed.meta,
    merged,
    extra: {
      for (final e in merged.entries)
        if (!lang.parsed.flat.containsKey(e.key)) e.key: e.value,
    },
  );
  out.addFile(ArchiveFile(zhPath, zhBytes.length, zhBytes));
  final encoded = ZipEncoder().encode(out);
  return encoded;
}
