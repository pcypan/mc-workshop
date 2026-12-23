/// 硬编码英文扫描：找出 jar 内「语言文件之外」的英文显示文本。
///
/// 与 deep_scan.dart 的区别：
/// - 覆盖面更广：所有 data/ + assets/ 下的 JSON/MCMETA、mod 元数据、
///   mods.toml、.snbt（FTB Quests 等）、KubeJS/CraftTweaker 脚本字面量，
///   以及 Java .class 常量池中的英文（后者**只报告、不自动回写**）。
/// - 每个命中项记录可精确定位的路径/字符区间，支持「勾选 → 翻译 → 回写」。
/// - 回写按字面量 span 做字符串级替换，原文件格式与无关字节原样保留。
/// - 扫描与回写的重活都是同步纯计算，可由 UI 放进 Isolate 执行。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import 'class_utf8.dart' show classUtf8Constants, looksLikeClassDisplayText;
import 'jar_rewrite.dart' show rewriteJarEntries;
import 'translatable_text.dart';
import 'glossary.dart' show applyGlossary;
import 'jar_utils.dart'
    show JarBackupMode, backupJarOriginalOrThrow, hasSignature;
import 'json_spans.dart' show escapeForJsonValue, jsonStringSpans;
import 'placeholders.dart' show checkTranslationKeepsPlaceholders, hasCjk;

export 'translatable_text.dart' show looksLikeDisplayText;

/// 硬编码文本的来源类型
enum HardcodedKind {
  json,
  toml,
  script,
  snbt,

  /// Java .class 常量池里的英文：只报告，不自动改写字节码
  classUtf8,
}

/// 一条硬编码英文命中记录
class HardcodedHit {
  /// jar 内文件路径，如 data/mymod/advancements/root.json
  final String jarEntry;

  /// 来源类型
  final HardcodedKind kind;

  /// 字段名（展示用），如 title / description / Component.literal
  final String field;

  /// 英文原文
  final String source;

  /// JSON / SNBT 专用：从根到该值的键路径（数组下标用字符串表示）
  final List<String> jsonPath;

  /// toml / script 专用：字面量在原文中的字符区间 [start, end)
  final int spanStart;
  final int spanEnd;

  HardcodedHit({
    required this.jarEntry,
    required this.kind,
    required this.field,
    required this.source,
    this.jsonPath = const [],
    this.spanStart = -1,
    this.spanEnd = -1,
  });

  /// 稳定的唯一标识（用于勾选去重）
  String get id => '$jarEntry|$field|$spanStart|${jsonPath.join('.')}|$source';

  /// 跨扫描稳定的忽略键（不含字节偏移，文件变动后仍然有效）
  String get ignoreKey => '$jarEntry|$field|$source';

  /// .class 常量池只做检测报告，自动改写字节码风险过高
  bool get canRewrite => kind != HardcodedKind.classUtf8;

  /// 展示用的位置描述
  String get location => jsonPath.isNotEmpty
      ? jsonPath.join(' › ')
      : (spanStart >= 0 ? '偏移 $spanStart' : field);
}

/// 扫描结果
class HardcodedScanResult {
  final bool ok;
  final String msg;
  final List<HardcodedHit> hits;
  final int filesScanned;
  final List<String> warns;

  HardcodedScanResult({
    required this.ok,
    required this.msg,
    this.hits = const [],
    this.filesScanned = 0,
    this.warns = const [],
  });

  /// 去重后的英文原文条数（一次翻译可覆盖多处）
  int get uniqueSources => {...hits.map((h) => h.source)}.length;

  /// 只能报告、无法自动回写的条目数（Java 代码内硬编码）
  int get reportOnlyCount => hits.where((h) => !h.canRewrite).length;

  /// 可勾选回写的条目
  List<HardcodedHit> get rewritable => hits.where((h) => h.canRewrite).toList();
}

/// 扫描选项
class HardcodedScanOptions {
  /// 是否扫描 KubeJS / CraftTweaker 脚本字面量
  bool scanScripts = true;

  /// 是否扫描 mods.toml / mod 元数据里的描述文本
  bool scanModMeta = true;

  /// 是否扫描 .snbt（FTB Quests / SNBT 配置）
  bool scanSnbt = true;

  /// 是否扫描 Java .class 常量池（只报告，不回写）
  bool scanClassConstants = true;

  /// 最多扫描的文本文件数（防止超大整合包卡死）
  int maxFiles = 3000;

  /// 最多扫描的 .class 文件数
  int maxClassFiles = 600;

  /// 单个文件最大字节数
  int maxFileBytes = 2 * 1024 * 1024;

  /// 单个 class 文件最多上报的疑似文本数
  int maxHitsPerClass = 20;

  HardcodedScanOptions();
}

/// mods.toml 中可翻译的键（只翻 description；modId / displayName /
/// authors / credits 都是专名，翻译反而有害）
final RegExp _tomlRe = RegExp(
  r'^\s*description\s*=\s*"([^"]*)"',
  multiLine: true,
);

/// 匹配 `方法名("字面量")` 的正则。group(2) 为字面量内容。
final RegExp _scriptRe = RegExp(
  '(?:^|[.\\s])(?:${scriptDisplayMethods.map(RegExp.escape).join('|')})\\s*\\(\\s*'
  '(["\'])((?:(?!\\1)[^"\'\\\\]|\\\\.)*)\\1',
);

/// SNBT 的可翻译键（不含 name：SNBT 里 name 常是注册名/ID）
const List<String> _snbtKeys = [
  'title',
  'description',
  'subtitle',
  'text',
  'tooltip',
  'message',
  'body',
  'lore',
  'pages',
  'hover',
  'quest_name',
  'chapter_name',
  'quest_description',
];

final String _snbtKeyPattern = _snbtKeys.map(RegExp.escape).join('|');

/// 单值形式：`title: "Some Quest"`
final RegExp _snbtScalarRe = RegExp(
  '^\\s*($_snbtKeyPattern)\\s*:\\s*"((?:[^"\\\\]|\\\\.)*)"',
  multiLine: true,
);

/// 数组形式：`description: [ "Line one", "Line two" ]`
final RegExp _snbtArrayRe = RegExp(
  '^\\s*($_snbtKeyPattern)\\s*:\\s*\\[([^\\]]*)\\]',
  multiLine: true,
  dotAll: true,
);

/// 数组内的字符串字面量
final RegExp _snbtStringRe = RegExp(r'"((?:[^"\\]|\\.)*)"');

/// 判断是否需要扫描的文本文件（排除语言文件与二进制）。
/// 注意：.class 是「仅报告」的独立通道，不走这里。
bool isScannableEntry(String name) {
  if (name.endsWith('/')) return false;
  final lower = name.toLowerCase();
  if (lower.contains('/lang/')) return false; // 语言文件由主流程处理
  if (lower.startsWith('meta-inf/') &&
      !lower.endsWith('mods.toml') &&
      !lower.endsWith('neoforge.mods.toml')) {
    return false;
  }
  if (lower.endsWith('.json') || lower.endsWith('.mcmeta')) return true;
  if (lower.endsWith('mcmod.info')) return true;
  if (lower.endsWith('mods.toml') || lower.endsWith('neoforge.mods.toml')) {
    return true;
  }
  if (lower.endsWith('.snbt')) return true;
  if (lower.endsWith('.js') &&
      (lower.startsWith('kubejs/') || lower.startsWith('data/'))) {
    return true;
  }
  if (lower.endsWith('.zs') && lower.startsWith('scripts/')) return true;
  return false;
}

/// 递归收集 JSON 中的展示文本，同时记录可回写的键路径。
void _collectJson(
  Object? node,
  List<String> path,
  String jarEntry,
  List<HardcodedHit> out, {
  String? arrayContext,
}) {
  if (node is Map<String, dynamic>) {
    node.forEach((k, v) {
      final p = [...path, k];
      if (v is String) {
        // 有自身键名时优先用键名；数组内的裸字符串才依赖父字段
        if (displayTextSafeKeys.contains(k) && looksLikeDisplayText(v)) {
          out.add(
            HardcodedHit(
              jarEntry: jarEntry,
              kind: HardcodedKind.json,
              field: k,
              source: v,
              jsonPath: p,
            ),
          );
        } else if (arrayContext != null &&
            displayTextSafeArrayKeys.contains(arrayContext) &&
            looksLikeDisplayText(v)) {
          out.add(
            HardcodedHit(
              jarEntry: jarEntry,
              kind: HardcodedKind.json,
              field: arrayContext,
              source: v,
              jsonPath: p,
            ),
          );
        }
      } else if (v is List) {
        _collectJson(v, p, jarEntry, out, arrayContext: k);
      } else if (v is Map) {
        // display.Name 特判：display 容器里的 Name 一定是展示名
        if (k == 'display' && v['Name'] is String) {
          final nv = v['Name'] as String;
          if (looksLikeDisplayText(nv)) {
            out.add(
              HardcodedHit(
                jarEntry: jarEntry,
                kind: HardcodedKind.json,
                field: 'display.Name',
                source: nv,
                jsonPath: [...p, 'Name'],
              ),
            );
          }
        }
        _collectJson(v, p, jarEntry, out);
      }
    });
  } else if (node is List) {
    for (var i = 0; i < node.length; i++) {
      final p = [...path, '$i'];
      final v = node[i];
      if (v is String) {
        if (arrayContext != null &&
            displayTextSafeArrayKeys.contains(arrayContext) &&
            looksLikeDisplayText(v)) {
          out.add(
            HardcodedHit(
              jarEntry: jarEntry,
              kind: HardcodedKind.json,
              field: arrayContext,
              source: v,
              jsonPath: p,
            ),
          );
        }
      } else if (v is Map || v is List) {
        _collectJson(v, p, jarEntry, out, arrayContext: arrayContext);
      }
    }
  }
}

/// 给命中项补上「原文中的字面量区间」（供 span 级保真回写）
void _addSpanHit(
  List<HardcodedHit> out, {
  required String jarEntry,
  required HardcodedKind kind,
  required String field,
  required String source,
  required String fullMatch,
  required int matchStart,
  required String literal,
}) {
  final g = fullMatch.lastIndexOf(literal);
  if (g < 0) return;
  final start = matchStart + g;
  out.add(
    HardcodedHit(
      jarEntry: jarEntry,
      kind: kind,
      field: field,
      source: literal,
      spanStart: start,
      spanEnd: start + literal.length,
    ),
  );
}

/// 收集脚本字面量
void _collectScript(String jarEntry, String text, List<HardcodedHit> out) {
  for (final m in _scriptRe.allMatches(text)) {
    final literal = m.group(2);
    if (literal == null || !looksLikeDisplayText(literal)) continue;
    _addSpanHit(
      out,
      jarEntry: jarEntry,
      kind: HardcodedKind.script,
      field: 'script',
      source: literal,
      fullMatch: m.group(0)!,
      matchStart: m.start,
      literal: literal,
    );
  }
}

/// 收集 mods.toml 的 description
void _collectToml(String jarEntry, String text, List<HardcodedHit> out) {
  for (final m in _tomlRe.allMatches(text)) {
    final value = m.group(1);
    if (value == null || !looksLikeDisplayText(value)) continue;
    _addSpanHit(
      out,
      jarEntry: jarEntry,
      kind: HardcodedKind.toml,
      field: 'description',
      source: value,
      fullMatch: m.group(0)!,
      matchStart: m.start,
      literal: value,
    );
  }
}

/// 收集 SNBT 的显示文本（单值 + 数组两种形式）
void _collectSnbt(String jarEntry, String text, List<HardcodedHit> out) {
  for (final m in _snbtScalarRe.allMatches(text)) {
    final value = m.group(2);
    if (value == null || !looksLikeDisplayText(value)) continue;
    _addSpanHit(
      out,
      jarEntry: jarEntry,
      kind: HardcodedKind.snbt,
      field: m.group(1) ?? 'snbt',
      source: value,
      fullMatch: m.group(0)!,
      matchStart: m.start,
      literal: value,
    );
  }
  for (final m in _snbtArrayRe.allMatches(text)) {
    final key = m.group(1) ?? 'snbt';
    final body = m.group(2);
    if (body == null) continue;
    final fullMatch = m.group(0)!;
    final bracket = fullMatch.indexOf('[');
    if (bracket < 0) continue;
    final bodyStart = m.start + bracket + 1;
    for (final sm in _snbtStringRe.allMatches(body)) {
      final value = sm.group(1);
      if (value == null || !looksLikeDisplayText(value)) continue;
      _addSpanHit(
        out,
        jarEntry: jarEntry,
        kind: HardcodedKind.snbt,
        field: key,
        source: value,
        fullMatch: sm.group(0)!,
        matchStart: bodyStart + sm.start,
        literal: value,
      );
    }
  }
}

/// 收集 .class 常量池中的疑似英文显示文本（只报告，不回写）
void _collectClass(
  String jarEntry,
  List<int> bytes,
  List<HardcodedHit> out,
  int maxHits,
) {
  var n = 0;
  for (final s in classUtf8Constants(bytes)) {
    if (n >= maxHits) break;
    if (!looksLikeClassDisplayText(s, looksLikeDisplayText)) continue;
    out.add(
      HardcodedHit(
        jarEntry: jarEntry,
        kind: HardcodedKind.classUtf8,
        field: '常量池 Utf8',
        source: s,
      ),
    );
    n++;
  }
}

/// mod 元数据（fabric.mod.json / mcmod.info）中只翻 description / summary，
/// 避免误翻 mod 名 / modId / 作者名。
const Set<String> _metaSafeKeys = {'description', 'summary'};

/// 扫描 jar 内所有「语言文件之外」的英文显示文本（只读，不改文件）。
///
/// 同步纯计算，可直接放进 Isolate.run；ZipDecoder 是懒解压的，只有候选
/// 文本条目与 .class 会真正 inflate，纹理/音效等二进制不会被触碰。
HardcodedScanResult scanHardcoded(
  String jarPath, {
  HardcodedScanOptions? options,
}) {
  final opt = options ?? HardcodedScanOptions();
  final hits = <HardcodedHit>[];
  final warns = <String>[];
  var filesScanned = 0;
  var classScanned = 0;
  var truncated = false;

  // archive 4.x 对非 zip 文件返回空 Archive 而不抛异常，先校验 magic 防止
  // 损坏的 jar 被当成"扫描成功但 0 命中"。读取失败（文件不存在等）也要
  // 转成 ok=false，而不是把异常抛给调用方。
  final List<int> rawBytes;
  try {
    rawBytes = File(jarPath).readAsBytesSync();
  } catch (e) {
    return HardcodedScanResult(ok: false, msg: '读取 jar 失败：$e');
  }
  if (rawBytes.length < 4 ||
      rawBytes[0] != 0x50 ||
      rawBytes[1] != 0x4b ||
      (rawBytes[2] != 0x03 && rawBytes[2] != 0x05 && rawBytes[2] != 0x07)) {
    return HardcodedScanResult(ok: false, msg: '读取 jar 失败：不是有效的 zip/jar');
  }
  Archive archive;
  try {
    archive = ZipDecoder(filenameEncoding: latin1).decodeBytes(rawBytes);
  } catch (e) {
    return HardcodedScanResult(ok: false, msg: '读取 jar 失败：$e');
  }

  for (final item in archive.files) {
    final name = item.name;
    final lower = name.toLowerCase();

    // Java 字节码：独立通道，只报告不回写
    if (lower.endsWith('.class')) {
      if (!opt.scanClassConstants) continue;
      if (classScanned >= opt.maxClassFiles) {
        truncated = true;
        continue;
      }
      final bytes = item.content as List<int>?;
      if (bytes == null || bytes.isEmpty) continue;
      classScanned++;
      _collectClass(name, bytes, hits, opt.maxHitsPerClass);
      continue;
    }

    if (!isScannableEntry(name)) continue;
    if (filesScanned >= opt.maxFiles) {
      truncated = true;
      continue;
    }
    final isSnbt = lower.endsWith('.snbt');
    if (isSnbt && !opt.scanSnbt) continue;
    final isScript = lower.endsWith('.js') || lower.endsWith('.zs');
    if (isScript && !opt.scanScripts) continue;
    final isMeta =
        lower.endsWith('fabric.mod.json') ||
        lower.endsWith('quilt.mod.json') ||
        lower.endsWith('mcmod.info') ||
        lower.endsWith('mods.toml') ||
        lower.endsWith('neoforge.mods.toml');
    if (isMeta && !opt.scanModMeta) continue;

    final content = item.content as List<int>?;
    if (content == null || content.isEmpty) continue;
    if (content.length > opt.maxFileBytes) {
      warns.add('跳过大文件：$name');
      continue;
    }
    String text;
    try {
      text = utf8.decode(content, allowMalformed: true);
    } catch (_) {
      continue;
    }
    filesScanned++;

    if (isScript) {
      _collectScript(name, text, hits);
      continue;
    }
    if (isSnbt) {
      _collectSnbt(name, text, hits);
      continue;
    }
    if (lower.endsWith('mods.toml') || lower.endsWith('neoforge.mods.toml')) {
      _collectToml(name, text, hits);
      continue;
    }
    try {
      final obj = jsonDecode(text);
      if (isMeta) {
        // mod 元数据：只取少数安全字段（顶层 + 一层容器）
        if (obj is Map<String, dynamic>) {
          obj.forEach((k, v) {
            if (_metaSafeKeys.contains(k) &&
                v is String &&
                looksLikeDisplayText(v)) {
              hits.add(
                HardcodedHit(
                  jarEntry: name,
                  kind: HardcodedKind.json,
                  field: k,
                  source: v,
                  jsonPath: [k],
                ),
              );
            }
          });
        }
      } else {
        _collectJson(obj, <String>[], name, hits);
      }
    } catch (_) {
      // 非法 JSON 跳过
    }
  }

  // 去重（同一位置可能被多条规则命中）
  final seen = <String>{};
  final unique = <HardcodedHit>[];
  for (final h in hits) {
    if (seen.add(h.id)) unique.add(h);
  }
  // 按文件路径排序，便于 UI 分组浏览；仅报告项排在各自文件末尾
  unique.sort((a, b) {
    final c = a.jarEntry.compareTo(b.jarEntry);
    if (c != 0) return c;
    final r = (a.canRewrite ? 0 : 1).compareTo(b.canRewrite ? 0 : 1);
    if (r != 0) return r;
    return a.spanStart.compareTo(b.spanStart);
  });

  final uniqueSources = {...unique.map((h) => h.source)}.length;
  final reportOnly = unique.where((h) => !h.canRewrite).length;
  final base = unique.isEmpty
      ? '未发现语言文件之外的英文显示文本'
      : '发现 ${unique.length} 处硬编码英文（$uniqueSources 条去重原文）'
            '，涉及 $filesScanned 个文本文件';
  final withReport = reportOnly > 0
      ? '$base；其中 $reportOnly 处在 Java 代码里（仅能定位，需改源码或反馈作者）'
      : base;
  return HardcodedScanResult(
    ok: true,
    msg: truncated ? '$withReport（已达扫描上限）' : withReport,
    hits: unique,
    filesScanned: filesScanned,
    warns: warns,
  );
}

/// 翻译回写结果
class HardcodedApplyResult {
  final bool ok;
  final String msg;
  final int scanned;
  final int translated;
  final int filesModified;
  final bool signed;
  final bool preview;
  final List<String> warns;

  /// 写回前的原版备份路径（`xxx.jar.disabled`，PCL 禁用格式）。
  /// 只在首次写回时生成，之后不会更新。
  final String? backupPath;

  /// (jarEntry, field, source, zh) 变更清单
  final List<(String, String, String, String)> changes;

  HardcodedApplyResult({
    required this.ok,
    required this.msg,
    this.scanned = 0,
    this.translated = 0,
    this.filesModified = 0,
    this.signed = false,
    this.preview = false,
    this.warns = const [],
    this.backupPath,
    this.changes = const [],
  });
}

/// 按 jsonPath 把容器里的字符串替换为译文。返回是否替换成功。
/// 仅在 JSON 原文无法定位字面量 span 时作为兜底使用（会重写整个文件）。
bool _setJsonValue(Object? root, List<String> path, String value) {
  if (root == null || path.isEmpty) return false;
  Object? cur = root;
  for (var i = 0; i < path.length - 1; i++) {
    final seg = path[i];
    if (cur is Map<String, dynamic>) {
      cur = cur[seg];
    } else if (cur is List) {
      final idx = int.tryParse(seg);
      if (idx == null || idx < 0 || idx >= cur.length) return false;
      cur = cur[idx];
    } else {
      return false;
    }
  }
  final last = path.last;
  if (cur is Map<String, dynamic>) {
    if (cur[last] is String) {
      cur[last] = value;
      return true;
    }
  } else if (cur is List) {
    final idx = int.tryParse(last);
    if (idx != null && idx >= 0 && idx < cur.length && cur[idx] is String) {
      cur[idx] = value;
      return true;
    }
  }
  return false;
}

/// 按字面量所用引号做转义（JSON / SNBT 用双引号，脚本可能用单引号）
String _escapeReplacement(String text, int spanStart, String zh) {
  final q = spanStart > 0 && spanStart <= text.length
      ? text[spanStart - 1]
      : '"';
  if (q == "'") {
    return zh.replaceAll('\\', '\\\\').replaceAll("'", "\\'");
  }
  return escapeForJsonValue(zh);
}

/// 校验译文：必须是中文、非空、且与原文不同、且保留占位符。
/// 返回 (可用译文, 警告列表)。
(Map<String, String>, List<String>) validateHardcodedTranslations(
  Map<String, String> flat,
  Map<String, String> translations,
) {
  final finalTr = <String, String>{};
  final warns = <String>[];
  for (final src in flat.keys) {
    final zh = translations[src];
    if (zh == null || zh.trim().isEmpty || zh == src || !hasCjk(zh)) {
      continue; // 没译成中文，保留原文
    }
    final missing = checkTranslationKeepsPlaceholders(src, zh);
    if (missing.isNotEmpty) {
      warns.add('译文缺失占位符 $missing，保留原文：$src');
      continue;
    }
    finalTr[src] = zh;
  }
  return (finalTr, warns);
}

/// 给定译文，构建改写并（可选）写回 jar。**同步纯计算，可放进 Isolate.run**。
///
/// 与 [applyHardcodedTranslations] 的区别：本函数不调用翻译后端，便于 UI
/// 在「翻译 → 人工编辑预览 → 写回」之间插入交互，并把重活移出主线程。
/// 回写采用字面量 span 替换，原文件格式与无关字节原样保留；整个流程只
/// 解析一次 zip，未改动的条目由 ZipEncoder 复用原始压缩数据。
HardcodedApplyResult applyHardcodedRewrites(
  String jarPath,
  List<HardcodedHit> selected,
  Map<String, String> translations, {
  Map<String, String> glossary = const {},
  bool preview = false,
  bool createBackup = true,
}) {
  final rewritable = selected.where((h) => h.canRewrite).toList();
  if (rewritable.isEmpty) {
    return HardcodedApplyResult(
      ok: false,
      msg: selected.isEmpty ? '未勾选任何条目' : '所勾选的都是 Java 代码内硬编码，无法自动回写',
    );
  }
  final flat = <String, String>{for (final h in rewritable) h.source: h.source};
  final warns = <String>[];

  // 1) 术语表精确预填；用户提供的译文（可能已人工修订）优先级更高
  final (prefilled, _) = applyGlossary(flat, glossary);
  final raw = <String, String>{...prefilled, ...translations};
  final (finalTr, validWarns) = validateHardcodedTranslations(flat, raw);
  warns.addAll(validWarns);

  // 2) 按文件分组
  final byEntry = <String, List<HardcodedHit>>{};
  for (final h in rewritable) {
    byEntry.putIfAbsent(h.jarEntry, () => []).add(h);
  }
  final modified = <String, List<int>>{};
  final changes = <(String, String, String, String)>[];

  // 3) 只解析一次 zip
  Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(File(jarPath).readAsBytesSync());
  } catch (e) {
    return HardcodedApplyResult(ok: false, msg: '读取 jar 失败：$e');
  }
  final rawTexts = <String, String>{};
  for (final item in archive.files) {
    if (byEntry.containsKey(item.name)) {
      final c = item.content as List<int>?;
      if (c != null) {
        rawTexts[item.name] = utf8.decode(c, allowMalformed: true);
      }
    }
  }

  for (final entry in byEntry.keys) {
    final text = rawTexts[entry];
    if (text == null) continue;
    final hs = byEntry[entry]!;
    final jsonHs = hs.where((h) => h.kind == HardcodedKind.json).toList();
    final spanHs = hs.where((h) => h.kind != HardcodedKind.json).toList();

    // span 级替换列表：(start, end, 转义后的译文, field, source)
    final replacements = <(int, int, String, String, String)>[];

    var jsonFallback = false;
    if (jsonHs.isNotEmpty) {
      final spans = jsonStringSpans(text);
      for (final h in jsonHs) {
        final zh = finalTr[h.source];
        if (zh == null) continue;
        final span = spans[h.jsonPath.join('.')];
        if (span == null || span.$2 > text.length) {
          jsonFallback = true;
          break;
        }
        replacements.add((
          span.$1,
          span.$2,
          escapeForJsonValue(zh),
          h.field,
          h.source,
        ));
      }
    }

    if (jsonFallback) {
      // 原文无法按路径定位字面量：退回「解析 + 重写整个文件」，
      // 保证功能不丢，但会丢失原格式（记录下来告知用户）。
      try {
        final obj = jsonDecode(text);
        var changed = false;
        for (final h in jsonHs) {
          final zh = finalTr[h.source];
          if (zh == null) continue;
          if (_setJsonValue(obj, h.jsonPath, zh)) {
            changes.add((entry, h.field, h.source, zh));
            changed = true;
          }
        }
        if (changed) {
          warns.add('$entry 无法定位字面量位置，已按 JSON 结构重写该文件');
          modified[entry] = utf8.encode(
            const JsonEncoder.withIndent('  ').convert(obj),
          );
        }
      } catch (_) {}
      continue;
    }

    for (final h in spanHs) {
      final zh = finalTr[h.source];
      if (zh == null || h.spanStart < 0 || h.spanEnd > text.length) continue;
      replacements.add((
        h.spanStart,
        h.spanEnd,
        _escapeReplacement(text, h.spanStart, zh),
        h.field,
        h.source,
      ));
    }

    if (replacements.isEmpty) continue;
    // 从后往前替换，避免前面的替换影响后面的偏移
    replacements.sort((a, b) => b.$1.compareTo(a.$1));
    var out = text;
    for (final (s, e, zh, field, src) in replacements) {
      out = '${out.substring(0, s)}$zh${out.substring(e)}';
      changes.add((entry, field, src, finalTr[src] ?? src));
    }
    if (out != text) modified[entry] = utf8.encode(out);
  }

  if (modified.isEmpty) {
    return HardcodedApplyResult(
      ok: true,
      msg: '没有可写入的译文（可能全部未译成中文或占位符校验未通过）',
      scanned: flat.length,
      warns: warns,
    );
  }

  // 签名判定必须排在 preview 之前：预览阶段就告诉用户「这个 jar 带签名、
  // 真写回会被跳过」，而不是先画一张「将改写 N 处」的饼、点下去却发现
  // 什么都没写。
  final signed = hasSignature(jarPath);
  if (signed) {
    // 签名 jar 一律不改写：剥离 META-INF/*.SF 会让 Forge 抛指纹违规事件，
    // 1.12 的 Ding 收到后必 NPE、整包崩在加载阶段（ThaumicRenaissance 实测）。
    // 这里直接按「跳过」返回，调用方按 warning 处理即可，不当失败重试。
    final baseMsg = preview
        ? '预览：jar 带签名（META-INF/*.SF），真写回会被跳过'
        : 'jar 带签名（META-INF/*.SF），改写会破坏签名并触发 Forge 指纹校验'
            '（1.12 的 Ding 会崩溃），已跳过（这些文案保持英文）';
    if (preview) {
      return HardcodedApplyResult(
        ok: true,
        msg: baseMsg,
        scanned: flat.length,
        preview: true,
        signed: true,
        warns: warns,
        changes: changes,
      );
    }
    return HardcodedApplyResult(
      ok: false,
      msg: baseMsg,
      scanned: flat.length,
      warns: warns,
      changes: changes,
      signed: true,
    );
  }

  if (preview) {
    return HardcodedApplyResult(
      ok: true,
      msg: '预览：将改写 ${modified.length} 个文件、${changes.length} 处文本（未写磁盘）',
      scanned: flat.length,
      translated: changes.length,
      filesModified: modified.length,
      preview: true,
      warns: warns,
      changes: changes,
    );
  }
  String? backupPath;
  // 写回是原地改写 xxx.jar，未修改的原版另存为 xxx.jar.disabled：
  // 统一走 jar_utils 的强制备份原语，与翻译/Patchouli/PCL 口径一致。
  // 备份失败抛 BackupFailedException，下面统一转成 ok:false，绝不覆盖原版。
  try {
    if (createBackup) {
      backupPath = backupJarOriginalOrThrow(jarPath, JarBackupMode.copyDisabled);
    }
  } catch (e) {
    return HardcodedApplyResult(
      ok: false,
      msg: '原版备份失败，已中止写回：$e',
      scanned: flat.length,
      warns: warns,
      changes: changes,
    );
  }
  try {
    final r = rewriteJarEntries(jarPath, modified, baseArchive: archive);
    if (r.skipped) {
      // 前置 hasSignature 之后这里理论上走不到（文件在两步之间被替换才可能）；
      // 仍然照实返回「跳过」，不能把 backupPath 当成写过。
      return HardcodedApplyResult(
        ok: false,
        msg: 'jar 带签名，已跳过写回（原 jar 未改动）',
        scanned: flat.length,
        warns: warns,
        changes: changes,
        signed: true,
      );
    }
    return HardcodedApplyResult(
      ok: true,
      msg:
          '已改写 ${modified.length} 个文件、${changes.length} 处文本',
      scanned: flat.length,
      translated: changes.length,
      filesModified: modified.length,
      signed: signed,
      warns: warns,
      backupPath: backupPath,
      changes: changes,
    );
  } catch (e) {
    return HardcodedApplyResult(
      ok: false,
      msg: '写回 jar 失败：$e',
      scanned: flat.length,
      warns: warns,
      changes: changes,
    );
  }
}

/// 把用户勾选的硬编码条目翻译后回写进 jar（原地覆盖）。
///
/// [backend] 为翻译函数（英文原文 -> 译文 + 警告），由 UI 层用后端工厂组装。
/// [preview] 为 true 时只计算变更、不写磁盘。
/// 同名原文只翻译一次；占位符丢失的译文会回退为原文。
///
/// 这是给「无需人工干预」场景和测试用的便捷包装；UI 若需要可编辑预览，
/// 应改用 [applyHardcodedRewrites] 自行编排翻译与写回。
Future<HardcodedApplyResult> applyHardcodedTranslations(
  String jarPath,
  List<HardcodedHit> selected,
  Future<(Map<String, String>, List<String>)> Function(Map<String, String>)
  backend, {
  Map<String, String> glossary = const {},
  bool preview = false,
  bool createBackup = true,
}) async {
  if (selected.isEmpty) {
    return HardcodedApplyResult(ok: false, msg: '未勾选任何条目');
  }
  final flat = <String, String>{
    for (final h in selected.where((h) => h.canRewrite)) h.source: h.source,
  };
  final warns = <String>[];

  // 1) 术语表精确预填，剩余交给后端
  final (prefilled, remaining) = applyGlossary(flat, glossary);
  final translations = <String, String>{...prefilled};
  if (remaining.isNotEmpty) {
    try {
      final (tr, w) = await backend(remaining);
      translations.addAll(tr);
      warns.addAll(w);
    } catch (e) {
      warns.add('翻译失败：$e');
    }
  }

  final result = applyHardcodedRewrites(
    jarPath,
    selected,
    translations,
    glossary: glossary,
    preview: preview,
    createBackup: createBackup,
  );
  return HardcodedApplyResult(
    ok: result.ok,
    msg: result.msg,
    scanned: result.scanned,
    translated: result.translated,
    filesModified: result.filesModified,
    signed: result.signed,
    preview: result.preview,
    warns: [...warns, ...result.warns],
    backupPath: result.backupPath,
    changes: result.changes,
  );
}
