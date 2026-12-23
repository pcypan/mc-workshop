/// Patchouli 手册（指南书）翻译。
///
/// 与 FTB Quests 的实例 SNBT 不同，Patchouli 手册是 **jar 内** 的结构化 JSON：
///   `assets/<modid>/patchouli_books/<book>/`
///     `book.json`                       书名 / 简介 / landingText
///     `en_us/book.json`                 本地化书名（可选）
///     `en_us/categories/*.json`         分类 name / description
///     `en_us/entries/*.json`            条目 name / description / pages[].text
///
/// 这里用 JSON 树按「字段路径」写回（不是字符 span），翻译结果写入同结构的
/// zh_cn/ 条目并原地重打包 jar（备份交给 rewriteJarEntries）。原 en_us 保留。
///
/// 手册文本里的 `$(l:entry)` / `$(item:...)` 等宏必须原样保留，故提供
/// protect/restore 一对函数，在送翻译前把宏换成私用区字符、译后还原。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import 'translatable_text.dart' show looksLikeDisplayText;
import 'jar_utils.dart' show JarBackupMode;
import 'jar_rewrite.dart' show rewriteJarEntries;
import 'placeholders.dart' show hasCjk;

/// Patchouli 中认定为「玩家可见文本」的 JSON 字段。
/// 刻意包含 name（Patchouli 里 name 就是分类/条目/书的显示名），
/// 但排除 version / icon / category / recipe / item 等注册名与配置字段。
const Set<String> kPatchouliTextKeys = {
  'name',
  'title',
  'subtitle',
  'description',
  'text',
  'landingText',
  'tooltip',
  'message',
};

/// 一条待译文本及其在 JSON 树中的写回路径。
class PatchouliText {
  /// 字段名（name / description / text …）。
  final String field;

  /// 人类可读位置，如 `entries/foo.json › pages[2].text`。
  final String location;

  final String source;

  /// JSON 树路径，String 为 Map key、int 为 List index。
  final List<Object> path;

  String translation;

  PatchouliText({
    required this.field,
    required this.location,
    required this.source,
    required this.path,
    this.translation = '',
  });

  Map<String, dynamic> toJson() => {
        'field': field,
        'location': location,
        'source': source,
        'path': path,
        'translation': translation,
      };
}

/// 一个 jar 内的一本手册（或一个 en_us 条目）的解析结果。
class PatchouliBookFile {
  final String jarPath;

  /// jar 内条目名，如 `assets/foo/patchouli_books/guide/en_us/entries/bar.json`
  final String entryName;

  /// 解析后的原始 JSON 树。
  final Map<String, dynamic> original;

  final List<PatchouliText> spans;

  PatchouliBookFile({
    required this.jarPath,
    required this.entryName,
    required this.original,
    required this.spans,
  });

  /// 去除 en_us/ 前缀后的可读相对路径，如 `entries/bar.json`。
  String get relative {
    final i = entryName.indexOf('/en_us/');
    return i >= 0 ? entryName.substring(i + 7) : entryName.split('/').last;
  }

  /// 目标 zh_cn 条目名。
  String get zhEntryName => entryName.replaceFirst('/en_us/', '/zh_cn/');

  /// 是否已有 zh_cn 条目（由扫描器填入）。
  bool hasZhEntry = false;

  Map<String, dynamic> toJson() => {
        'jarPath': jarPath,
        'entryName': entryName,
        'spans': [for (final s in spans) s.toJson()],
        'hasZhEntry': hasZhEntry,
      };
}

class PatchouliScanResult {
  final List<PatchouliBookFile> files;

  /// 发现的 book 数量（按 `assets/*/patchouli_books/<book>/` 去重）。
  final Set<String> bookIds;

  PatchouliScanResult({this.files = const [], this.bookIds = const {}});

  int get totalTexts => files.fold(0, (s, f) => s + f.spans.length);

  int get pendingTexts => files.fold(
      0,
      (s, f) =>
          s + f.spans.where((x) => x.translation.isEmpty).length);
}

/// 递归遍历 JSON，收集展示文本。
/// [field] 是父级 key（含 `text` 文本组件）；[path] 是当前节点路径。
void _walkPatchouli(
  dynamic value,
  List<Object> path,
  String field,
  String location,
  List<PatchouliText> out,
) {
  if (value is String) {
    if (kPatchouliTextKeys.contains(field) &&
        looksLikeDisplayText(value) &&
        !hasCjk(value)) {
      out.add(PatchouliText(
        field: field,
        location: location,
        source: value,
        path: List<Object>.from(path),
      ));
    }
    return;
  }
  if (value is List) {
    for (var i = 0; i < value.length; i++) {
      _walkPatchouli(value[i], [...path, i], field, location, out);
    }
    return;
  }
  if (value is Map) {
    for (final e in value.entries) {
      final key = e.key.toString();
      _walkPatchouli(e.value, [...path, key], key, location, out);
    }
  }
}

/// 纯函数：从 Patchouli JSON 提取待译文本（便于单测，不碰 jar）。
List<PatchouliText> extractPatchouliTexts(
  Map<String, dynamic> json, {
  String location = '',
}) {
  final out = <PatchouliText>[];
  _walkPatchouli(json, const [], '', location, out);
  return out;
}

/// 扫描 jar 内所有 Patchouli 手册 en_us 条目。
/// 只读 en_us（英文源），zh_cn 存在与否单独标记，不覆盖官方中文。
PatchouliScanResult scanPatchouliBooks(String jarPath) {
  final files = <PatchouliBookFile>[];
  final bookIds = <String>{};
  try {
    final bytes = File(jarPath).readAsBytesSync();
    final archive = ZipDecoder().decodeBytes(bytes);
    final zhNames = <String>{
      for (final f in archive.files)
        if (f.name.contains('/zh_cn/')) f.name,
    };

    for (final f in archive.files) {
      final name = f.name;
      if (!name.contains('/patchouli_books/')) continue;
      if (!name.contains('/en_us/')) continue;
      if (!name.toLowerCase().endsWith('.json')) continue;
      // 忽略模板目录（含宏占位，不是给玩家的成文）。
      if (name.contains('/templates/')) continue;
      try {
        final decoded = utf8.decode(f.content as List<int>, allowMalformed: true);
        final json = jsonDecode(decoded);
        if (json is! Map<String, dynamic>) continue;
        final spans = extractPatchouliTexts(json, location: name);
        // 记录 book id：patchouli_books/<book>/en_us/...
        final marker = '/patchouli_books/';
        final mi = name.indexOf(marker);
        if (mi >= 0) {
          final rest = name.substring(mi + marker.length);
          final book = rest.split('/').first;
          if (book.isNotEmpty) bookIds.add(book);
        }
        final zh = name.replaceFirst('/en_us/', '/zh_cn/');
        final file = PatchouliBookFile(
          jarPath: jarPath,
          entryName: name,
          original: json,
          spans: spans,
        )..hasZhEntry = zhNames.contains(zh);
        files.add(file);
      } catch (_) {
        // 单个 JSON 损坏不影响整本手册。
      }
    }
  } catch (_) {
    // jar 读取失败：返回空结果，由 UI 给出提示。
  }
  files.sort((a, b) => a.entryName.compareTo(b.entryName));
  return PatchouliScanResult(files: files, bookIds: bookIds);
}

/// 按 path 把译文写进 JSON 树。
void _setByPath(Map<String, dynamic> root, List<Object> path, String value) {
  if (path.isEmpty) return;
  dynamic node = root;
  for (var i = 0; i < path.length - 1; i++) {
    final p = path[i];
    if (p is String) {
      if (node is! Map || !node.containsKey(p)) return;
      node = node[p];
    } else if (p is int) {
      if (node is! List || p < 0 || p >= node.length) return;
      node = node[p];
    } else {
      return;
    }
  }
  final last = path.last;
  if (last is String) {
    if (node is Map && node.containsKey(last)) node[last] = value;
  } else if (last is int) {
    if (node is List && last >= 0 && last < node.length) node[last] = value;
  }
}

/// 生成 Patchouli 的 zh_cn 资源包条目（entryName → UTF-8 JSON）。
///
/// Patchouli 通过 Minecraft 的 ResourceManager 加载本地化文件，因此把
/// `assets/<ns>/patchouli_books/<book>/zh_cn/*.json` 放进资源包即可覆盖
/// 原 jar 的英文手册，**无需改写 JAR**。这是整合包一键汉化复用的入口。
/// 没有译文的文件不生成条目；不修改传入的扫描对象。
Map<String, List<int>> buildPatchouliResourcePackEntries(
  List<PatchouliBookFile> files,
) {
  final out = <String, List<int>>{};
  for (final file in files) {
    final done = file.spans.where((s) => s.translation.isNotEmpty).toList();
    if (done.isEmpty) continue;
    final tree = jsonDecode(jsonEncode(file.original)) as Map<String, dynamic>;
    for (final s in done) {
      _setByPath(tree, s.path, s.translation);
    }
    // 保留已有 zh_cn 时不覆盖：资源包优先级高于 jar，用户已装官方中文
    // 仍可能被本包盖住，这里给出提示由上层 warnings 汇总。
    out[file.zhEntryName] = utf8.encode(jsonEncode(tree));
  }
  return out;
}

/// 已有 zh_cn 条目的手册文件（供上层提示"资源包会覆盖原中文"）。
List<PatchouliBookFile> patchouliFilesWithExistingZh(List<PatchouliBookFile> files) =>
    files.where((f) => f.hasZhEntry && f.spans.any((s) => s.translation.isNotEmpty)).toList();

class PatchouliApplyResult {
  final int filesWritten;
  final int textsWritten;
  final List<String> backups;
  final List<String> warnings;
  final bool signed;

  const PatchouliApplyResult({
    this.filesWritten = 0,
    this.textsWritten = 0,
    this.backups = const [],
    this.warnings = const [],
    this.signed = false,
  });
}

/// 把译文写入 zh_cn 条目并重打包 jar（文件名保持不变、就地覆盖）。
///
/// 每个 jar 只备份一次：优先用 [backupMode]（新逻辑，原版存同目录
/// `xxx.jar.disabled`，与 PCL / 翻译模块一致）；[backupDir] 为旧式独立目录
/// 备份，仅兼容旧调用；两者都不传则不备份。
/// 同一 jar 的多个条目合并为一次 rewriteJarEntries 调用。
Future<PatchouliApplyResult> applyPatchouliTranslations(
  List<PatchouliBookFile> files, {
  String? backupDir,
  JarBackupMode? backupMode,
}) async {
  var textsWritten = 0;
  final warnings = <String>[];
  final backups = <String>[];
  var signed = false;

  // 按 jar 分组：一个 jar 一次重打包。
  final byJar = <String, List<PatchouliBookFile>>{};
  for (final f in files) {
    byJar.putIfAbsent(f.jarPath, () => []).add(f);
  }

  var filesWritten = 0;
  for (final entry in byJar.entries) {
    final jarPath = entry.key;
    final newEntries = <String, List<int>>{};
    // 先只算待写条数，写回成功后才累加到 textsWritten：
    // 旧实现边构建边累加，签名 jar 被 skipped 后计数没回滚，出现
    // 「filesWritten=0 却 textsWritten=N」的虚报。
    var pendingTexts = 0;
    for (final file in entry.value) {
      final done = file.spans.where((s) => s.translation.isNotEmpty).toList();
      if (done.isEmpty) continue;
      // 深拷贝：jsonDecode(jsonEncode) 避免改动原扫描对象。
      final tree = jsonDecode(jsonEncode(file.original)) as Map<String, dynamic>;
      for (final s in done) {
        _setByPath(tree, s.path, s.translation);
        pendingTexts++;
      }
      newEntries[file.zhEntryName] = utf8.encode(jsonEncode(tree));
    }
    if (newEntries.isEmpty) continue;
    try {
      final r = rewriteJarEntries(
        jarPath,
        newEntries,
        backupMode: backupMode,
        backupDir: backupDir,
      );
      if (r.skipped) {
        // 签名 jar 不写：手册译文**没有**写进 jar，也不再自动导出资源包，
        // 只能提示用户改走「资源包」模式（旧文案说「已改走资源包」是假承诺）。
        warnings.add(
            '${jarPath.split(Platform.pathSeparator).last} 带签名，已跳过手册写回'
            '（原 jar 未改动）；请改用「资源包」模式导出');
        signed = true;
        continue;
      }
      if (r.backup != null) backups.add(r.backup!);
      signed = signed || r.signed;
      filesWritten += newEntries.length;
      textsWritten += pendingTexts;
    } catch (e) {
      warnings.add('${jarPath.split(Platform.pathSeparator).last} 写回失败：$e');
    }
  }

  return PatchouliApplyResult(
    filesWritten: filesWritten,
    textsWritten: textsWritten,
    backups: backups,
    warnings: warnings,
    signed: signed,
  );
}

/// Patchouli 手册宏，如 `$(l:entries/foo)` / `$(item:minecraft:stone)` / `$(b)`。
final RegExp patchouliMacroRe = RegExp(r'\$\([^)]*\)');

String _token(int i) => String.fromCharCode(0xE000 + i);

/// 把 Patchouli 宏替换为私用区字符，返回 (受保护文本, 宏列表)。
/// 宏列表按顺序与 token 一一对应，[restorePatchouliMacros] 时还原。
(String, List<String>) protectPatchouliMacros(String text) {
  final macros = <String>[];
  final protected = text.replaceAllMapped(patchouliMacroRe, (m) {
    if (macros.length >= 0x1000) return m.group(0)!; // 超量保护则放弃该宏
    final token = _token(macros.length);
    macros.add(m.group(0)!);
    return token;
  });
  return (protected, macros);
}

/// 还原被 [protectPatchouliMacros] 替换的宏。
/// AI 若改动了 token 本身，则原样返回该片段（不会丢宏文本）。
String restorePatchouliMacros(String text, List<String> macros) {
  var out = text;
  for (var i = 0; i < macros.length; i++) {
    out = out.replaceAll(_token(i), macros[i]);
  }
  return out;
}
