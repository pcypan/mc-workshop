/// Bukkit / Spigot / Paper / BungeeCord / Velocity 服务器插件文案汉化。
///
/// 服务器插件不像 Mod 有 `lang/en_us.json` 这套标准：文案散在
/// `plugin.yml`（插件描述、命令说明/用法、权限说明）、BungeeCord 的
/// `bungee.yml`、Velocity 的 `velocity-plugin.json`（描述字段），
/// 以及 `config.yml` / `messages*.yml` 这类 YAML 里。本模块只做两件事：
///
/// 1. [extractServerPluginTexts]：从「jar 内相对路径 → 文本内容」的映射里
///    挑出值得翻译的字符串，带上它在文件里的**行号**；
/// 2. [applyServerPluginTranslations]：按行号把译文写回，**只改值、不动结构**。
///
/// 刻意做成行级改写而不是「解析 YAML 再序列化」：服务端插件配置里大量注释
/// 和手写缩进是运维的现场笔记，重新序列化会把它们连同键序一起抹掉。
///
/// 保守原则：宁可漏译（留下英文），也不能把 `material: DIAMOND_SWORD`
/// 这类技术值当文案翻掉——那样插件会直接加载失败。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';

import 'jar_rewrite.dart' show rewriteJarEntries;
import 'jar_utils.dart' show JarBackupMode;
import 'placeholders.dart';

/// 一条待翻译的插件文案。
class ServerPluginText {
  ServerPluginText({
    required this.file,
    required this.path,
    required this.line,
    required this.source,
    this.translation = '',
    this.json = false,
  });

  /// jar 内相对路径，如 `plugin.yml`、`messages.yml`。
  final String file;

  /// YAML 键路径，如 `commands.home.description`。
  final String path;

  /// 1 起始的行号（JSON 描述文件为 0）。
  final int line;

  /// 原文（已去掉引号与行内注释）。
  final String source;

  /// 译文；为空表示还没翻。
  String translation;

  /// 是否来自 `velocity-plugin.json` 这类 JSON 描述文件。
  final bool json;

  bool get isEmpty => translation.trim().isEmpty;

  /// 翻译后仍未包含中日韩字符，视为「仍是英文」。
  bool get stillEnglish => !_cjkRe.hasMatch(translation);
}

class ServerPluginScanResult {
  ServerPluginScanResult(this.files, this.texts);

  /// 参与扫描的文件（相对路径 → 内容），按路径排序。
  final List<String> files;
  final List<ServerPluginText> texts;

  int get totalTexts => texts.length;
  int get pendingTexts => texts.where((t) => t.isEmpty).length;
}

final RegExp _cjkRe = RegExp(r'[\u4e00-\u9fff]');
final RegExp _letterRe = RegExp(r'[A-Za-z]');
final RegExp _lineRe = RegExp(r'^(\s*)([^\s#][^:]*?):(\s*)(.*)$');
final RegExp _tokenOnly = RegExp(r'^[A-Za-z0-9_.\-]+$');

/// `plugin.yml` 里明确是给人看的键（其余一律不碰）。
const Set<String> _pluginYmlValueKeys = {'description', 'usage', 'permission-message'};

/// 消息类文件名（去掉 `.yml` 前缀后）判定。
const Set<String> _messageFileStems = {
  'messages',
  'message',
  'lang',
  'language',
  'strings',
  'locale',
  'config',
  'en_us',
  'en',
};

/// 该文件是否属于「消息类」YAML（含 plugin.yml / bungee.yml），
/// 或 Velocity 的 `velocity-plugin.json`。
bool isServerPluginMessageFile(String relPath) {
  final p = relPath.replaceAll('\\', '/');
  final lower = p.toLowerCase();
  if (lower == 'plugin.yml' ||
      lower == 'plugin.yaml' ||
      lower == 'bungee.yml' ||
      lower == 'bungee.yaml') {
    return true;
  }
  if (lower == 'velocity-plugin.json') return true;
  if (!lower.endsWith('.yml') && !lower.endsWith('.yaml')) return false;
  final segs = lower.split('/');
  final name = segs.last;
  final stem = name.substring(0, name.length - (lower.endsWith('.yaml') ? 5 : 4));
  if (_messageFileStems.contains(stem)) return true;
  // messages/en_US.yml、lang/zh_CN.yml、i18n/xx.yml 这类目录形态。
  if (segs.length >= 2) {
    final dir = segs[segs.length - 2];
    if (dir == 'messages' || dir == 'lang' || dir == 'language' || dir == 'i18n') {
      return true;
    }
  }
  return false;
}

/// 值是否像「给人看的英文句子」，而不是技术值。
///
/// 覆盖的误判来源：`material: DIAMOND_SWORD`、`path: plugins/Foo`、
/// `url: https://…`、`cmd: /home`、`{0}` 占位符、纯数字、纯 token。
bool looksLikeServerPluginText(String value) {
  var v = value.trim();
  // 服务器插件的提示语绝大多数以颜色码开头（`&cYou do not have permission`）。
  // 以前这里见到 `&` 就整条丢弃，等于把最该翻的那批文案全挡在门外；
  // 现在先剥掉颜色码，再对「剩下的自然语言」做全部判断。
  v = v.replaceAll(RegExp(r'[&§][0-9a-fk-orA-FLKMNO-R]'), '').trim();
  if (v.length < 4 || v.length > 400) return false;
  if (!_letterRe.hasMatch(v)) return false;
  if (_cjkRe.hasMatch(v)) return false;
  if (v.contains('://')) return false;
  if (v.startsWith('/') || v.startsWith(r'$') || v.startsWith('<')) return false;
  if (_tokenOnly.hasMatch(v)) return false;
  if (v.startsWith('{') || v.startsWith('[') || v.startsWith('&') || v.startsWith('*')) {
    return false;
  }
  // 纯颜色码（`&8[&aShop&8]`）剥掉后没剩下字母，就不算文案。
  if (!_letterRe.hasMatch(v)) return false;
  // 至少两个词，或者以句末标点收尾，才算自然语言。
  final words = v.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
  final endsSentence = RegExp(r'[.!?:]$').hasMatch(v);
  return words >= 2 || endsSentence;
}

/// 从「相对路径 → 文本」映射里抽取待翻译文案。
ServerPluginScanResult extractServerPluginTexts(Map<String, String> files) {
  final scanned = <String>[];
  final texts = <ServerPluginText>[];
  final paths = files.keys.where(isServerPluginMessageFile).toList()..sort();
  for (final rel in paths) {
    final content = files[rel] ?? '';
    if (content.isEmpty) continue;
    scanned.add(rel);
    final lower = rel.replaceAll('\\', '/').toLowerCase();
    if (lower == 'velocity-plugin.json') {
      _scanVelocityJson(rel, content, texts);
      continue;
    }
    final isDescriptorYml = lower.endsWith('plugin.yml') ||
        lower.endsWith('plugin.yaml') ||
        lower.endsWith('bungee.yml') ||
        lower.endsWith('bungee.yaml');
    _scanFile(rel, content, texts, pluginYml: isDescriptorYml);
  }
  return ServerPluginScanResult(scanned, texts);
}

/// Velocity 的 `velocity-plugin.json`：只取 `description`（字符串或字符串数组）。
///
/// 其它字段（id / name / version / authors / dependencies）都是标识或人名，
/// 翻它们会让插件依赖解析失败。
void _scanVelocityJson(
  String rel,
  String content,
  List<ServerPluginText> out,
) {
  Object? decoded;
  try {
    decoded = jsonDecode(content);
  } catch (_) {
    return;
  }
  if (decoded is! Map) return;
  final d = decoded['description'];
  if (d is String && looksLikeServerPluginText(d)) {
    out.add(ServerPluginText(
        file: rel, path: 'description', line: 0, source: d, json: true));
    return;
  }
  if (d is List) {
    for (var i = 0; i < d.length; i++) {
      final v = d[i];
      if (v is String && looksLikeServerPluginText(v)) {
        out.add(ServerPluginText(
          file: rel,
          path: 'description[$i]',
          line: 0,
          source: v,
          json: true,
        ));
      }
    }
  }
}

void _scanFile(
  String rel,
  String content,
  List<ServerPluginText> out, {
  required bool pluginYml,
}) {
  final stack = <(int, String)>[];
  // 序列项（`- "..."`）没有键名，用 `父路径[n]` 当定位串，写回按行替换。
  final listCounters = <String, int>{};
  final lines = content.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final raw = lines[i];
    final trimmedLeft = raw.trimLeft();
    if (trimmedLeft.isEmpty || trimmedLeft.startsWith('#')) continue;
    if (trimmedLeft.startsWith('-')) {
      // messages.yml / kits.yml 里常用列表逐条写提示语，以前整行跳过。
      final item = _parseListItem(trimmedLeft);
      if (item == null) continue;
      if (!looksLikeServerPluginText(item)) continue;
      if (pluginYml) continue; // plugin.yml 的列表是依赖/作者，不是文案
      final parent = stack.map((e) => e.$2).join('.');
      final idx = listCounters[parent] = (listCounters[parent] ?? -1) + 1;
      out.add(ServerPluginText(
        file: rel,
        path: '$parent[$idx]',
        line: i + 1,
        source: item,
      ));
      continue;
    }
    final m = _lineRe.firstMatch(raw);
    if (m == null) continue;
    final indent = m.group(1)!.length;
    final key = _unquoteKey(m.group(2)!.trim());
    while (stack.isNotEmpty && stack.last.$1 >= indent) {
      stack.removeLast();
    }
    stack.add((indent, key));
    final path = stack.map((e) => e.$2).join('.');

    final parsed = _parseValue(m.group(4)!);
    if (parsed == null) continue; // 空值 / 只有注释：这是父节点
    final value = parsed.$1;

    // plugin.yml 只认明确给人看的键；消息类文件里所有标量都是候选，
    // 再由 looksLikeServerPluginText 挡掉技术值。
    if (pluginYml && !_pluginYmlInteresting(path.split('.'))) continue;
    if (!looksLikeServerPluginText(value)) continue;
    out.add(ServerPluginText(file: rel, path: path, line: i + 1, source: value));
  }
}

/// `plugin.yml` 只认 description / usage / permission-message，
/// 命令与权限两类还要求父路径形态正确。
bool _pluginYmlInteresting(List<String> keys) {
  if (keys.isEmpty) return false;
  final last = keys.last;
  if (!_pluginYmlValueKeys.contains(last)) return false;
  if (keys.length == 1) return last == 'description';
  final parent = keys[keys.length - 2];
  if (keys.length == 3 && (keys[0] == 'commands' || keys[0] == 'permissions')) {
    return true;
  }
  // permissions.<node> 的节点名可以带点，最后一段是 description 就算。
  return parent.isNotEmpty && keys.contains('permissions');
}

/// 解析 `- value`（YAML 序列项）。返回去掉短横与引号后的值。
String? _parseListItem(String trimmedLeft) {
  var rest = trimmedLeft.substring(1).trimLeft();
  if (rest.isEmpty) return null;
  final parsed = _parseValue(rest);
  return parsed?.$1;
}

/// 解析冒号后的值：返回 (值, 引号) —— 引号为 `"` / `'` / 空。
/// 空值或只剩注释时返回 null。
(String, String)? _parseValue(String tail) {
  var t = tail.trim();
  if (t.isEmpty) return null;
  if (t.startsWith('#')) return null;
  if (t.startsWith('"')) {
    final end = _findClosing(t, '"');
    if (end < 0) return null;
    return (_unescapeDouble(t.substring(1, end)), '"');
  }
  if (t.startsWith("'")) {
    final end = _findClosing(t, "'");
    if (end < 0) return null;
    return (t.substring(1, end).replaceAll("''", "'"), "'");
  }
  final hash = t.indexOf(' #');
  if (hash >= 0) t = t.substring(0, hash).trimRight();
  if (t.isEmpty) return null;
  return (t, '');
}

int _findClosing(String s, String quote) {
  for (var i = 1; i < s.length; i++) {
    if (quote == '"' && s[i] == r'\') {
      i++; // 跳过被转义的字符
      continue;
    }
    if (s[i] == quote) {
      if (quote == "'" && i + 1 < s.length && s[i + 1] == "'") {
        i++;
        continue;
      }
      return i;
    }
  }
  return -1;
}

String _unescapeDouble(String s) => s
    .replaceAll(r'\"', '"')
    .replaceAll(r'\n', '\n')
    .replaceAll(r'\t', '\t');

String _unquoteKey(String key) {
  if (key.length >= 2 &&
      ((key.startsWith('"') && key.endsWith('"')) ||
          (key.startsWith("'") && key.endsWith("'")))) {
    return key.substring(1, key.length - 1);
  }
  return key;
}

/// 按行号把译文写回，返回新的「路径 → 内容」映射。
///
/// 只替换被 [texts] 指到的行；占位符数量变化的译文会被丢弃（宁可留英文，
/// 也不能让 `%s` 缺失导致服务端报 Formatter 异常）。
Map<String, String> applyServerPluginTranslations(
  Map<String, String> files,
  Iterable<ServerPluginText> texts, {
  void Function(String reason)? onSkip,
}) {
  final byFile = <String, List<ServerPluginText>>{};
  final jsonByFile = <String, List<ServerPluginText>>{};
  for (final t in texts) {
    if (t.translation.trim().isEmpty) continue;
    if (countPlaceholders(t.translation) != countPlaceholders(t.source)) {
      onSkip?.call('占位符不一致：${t.file}:${t.line} ${t.path}');
      continue;
    }
    if (!_cjkRe.hasMatch(t.translation)) {
      onSkip?.call('译文不含中文：${t.file}:${t.line} ${t.path}');
      continue;
    }
    if (t.json) {
      jsonByFile.putIfAbsent(t.file, () => []).add(t);
    } else {
      byFile.putIfAbsent(t.file, () => []).add(t);
    }
  }
  if (byFile.isEmpty && jsonByFile.isEmpty) {
    return Map<String, String>.from(files);
  }

  final out = Map<String, String>.from(files);
  byFile.forEach((rel, items) {
    final content = out[rel];
    if (content == null) return;
    final lines = content.split('\n');
    for (final t in items) {
      final idx = t.line - 1;
      if (idx < 0 || idx >= lines.length) continue;
      // 序列项与键值行分开重建，避免把 `- "文案"` 改写成 `文案:`。
      final replaced = lines[idx].trimLeft().startsWith('-')
          ? _replaceListItemOnLine(lines[idx], t)
          : _replaceValueOnLine(lines[idx], t);
      if (replaced != null) lines[idx] = replaced;
    }
    out[rel] = lines.join('\n');
  });
  jsonByFile.forEach((rel, items) {
    final content = out[rel];
    if (content == null) return;
    try {
      final decoded = jsonDecode(content);
      if (decoded is! Map) return;
      for (final t in items) {
        final zh = t.translation.trim();
        if (t.path == 'description') {
          decoded['description'] = zh;
          continue;
        }
        final m = RegExp(r'^description\[(\d+)\]$').firstMatch(t.path);
        if (m == null) continue;
        final list = decoded['description'];
        if (list is! List) continue;
        final i = int.parse(m.group(1)!);
        if (i < list.length) list[i] = zh;
      }
      out[rel] = const JsonEncoder.withIndent('  ').convert(decoded);
    } catch (_) {
      // 坏 JSON 原样保留，绝不写坏插件描述。
    }
  });
  return out;
}

/// 在原行上换掉值，保留缩进、键名、行内注释与原有引号风格。
String? _replaceValueOnLine(String line, ServerPluginText t) {
  final m = _lineRe.firstMatch(line);
  if (m == null) return null;
  final tail = m.group(4)!;
  final parsed = _parseValue(tail);
  final quote = parsed?.$2 ?? '';
  final comment = _commentWithGap(tail);
  final encoded = _encodeValue(t.translation.trim(), quote);
  final spacer = ' ';
  final buffer = StringBuffer()
    ..write(m.group(1))
    ..write(m.group(2))
    ..write(':')
    ..write(spacer)
    ..write(encoded);
  // comment 自带前置空格，直接拼回去就能还原原来的对齐。
  if (comment != null) buffer.write(comment);
  return buffer.toString();
}

/// 把 `- "文案"` 里的值换掉，保留缩进、短横、引号风格与行内注释。
String? _replaceListItemOnLine(String line, ServerPluginText t) {
  final m = RegExp(r'^(\s*-\s*)(.*)$').firstMatch(line);
  if (m == null) return null;
  final tail = m.group(2)!;
  final parsed = _parseValue(tail);
  if (parsed == null) return null;
  final quote = parsed.$2;
  final comment = _commentWithGap(tail);
  final encoded = _encodeValue(t.translation.trim(), quote);
  final buffer = StringBuffer()
    ..write(m.group(1))
    ..write(encoded);
  if (comment != null) buffer.write(comment);
  return buffer.toString();
}

/// 取行内注释（连同它前面的空格，如 `    # 说明`），没有则 null。
///
/// 把空格一起带走是为了回写时一字不差地还原排版——运维常拿多个空格把
/// 注释对齐成一列。
String? _commentWithGap(String tail) {
  if (tail.trim().isEmpty || tail.trimLeft().startsWith('#')) return null;
  final t = tail.trim();
  if (t.startsWith('"') || t.startsWith("'")) {
    final q = t[0];
    final end = _findClosing(t, q);
    if (end < 0) return null;
    final rest = t.substring(end + 1);
    return rest.trimLeft().startsWith('#') ? rest : null;
  }
  // 注释的 `#` 必须紧跟在空白之后，否则是值里的井号（如 `#channel`）。
  for (var i = 1; i < t.length; i++) {
    if (t[i] != '#') continue;
    if (!RegExp(r'[ \t]').hasMatch(t[i - 1])) continue;
    var start = i - 1;
    while (start > 0 && RegExp(r'[ \t]').hasMatch(t[start - 1])) {
      start--;
    }
    return t.substring(start);
  }
  return null;
}

String _encodeValue(String value, String quote) {  if (quote == '"') {
    final escaped = value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
    return '"$escaped"';
  }
  if (quote == "'") return "'${value.replaceAll("'", "''")}'";
  final needsQuote =
      RegExp("[\\[\\]{}*&!|>@`\"'#%]").hasMatch(value[0]) ||
          value.contains(': ') ||
          value.contains(' #') ||
          value.endsWith(' ') ||
          value.endsWith(':');
  if (!needsQuote) return value;
  final escaped = value.replaceAll(r'\', r'\\').replaceAll('"', r'\"');
  return '"$escaped"';
}

// ---------------------------------------------------------------------------
// jar 级：扫描一个插件 jar，或把译文写回去
// ---------------------------------------------------------------------------

/// 单个插件 jar 的扫描结果。
class ServerPluginJarScan {
  ServerPluginJarScan({
    required this.jarPath,
    required this.files,
    required this.scan,
  });

  final String jarPath;

  /// jar 内消息类文件的原文（相对路径 → 内容），回写时按它比对。
  final Map<String, String> files;

  final ServerPluginScanResult scan;

  /// 根目录有 plugin.yml / bungee.yml / velocity-plugin.json 才算「像个服务器插件」。
  bool get looksLikePlugin => files.keys.any((k) {
        final n = k.replaceAll('\\', '/').toLowerCase();
        return n == 'plugin.yml' ||
            n == 'plugin.yaml' ||
            n == 'bungee.yml' ||
            n == 'bungee.yaml' ||
            n == 'velocity-plugin.json';
      });
}

/// 读取 jar 里所有消息类 YAML 并抽取待翻译文案。
///
/// 只解码文本类条目；class、贴图等二进制完全不碰，也不会把整个 jar 塞进内存
/// 之外的地方（archive 本身仍需解压索引）。
ServerPluginJarScan scanServerPluginJar(String jarPath) {
  final archive = ZipDecoder().decodeBytes(
    File(jarPath).readAsBytesSync(),
    verify: false,
  );
  final files = <String, String>{};
  for (final f in archive) {
    if (!f.isFile) continue;
    final name = f.name.replaceAll('\\', '/');
    if (!isServerPluginMessageFile(name)) continue;
    // 单个 YAML 超过 4MB 基本不是文案（而是数据表），跳过省内存。
    if (f.size > 4 * 1024 * 1024 || f.size == 0) continue;
    final content = f.content as List<int>;
    var text = utf8.decode(content, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    files[name] = text;
  }
  return ServerPluginJarScan(
    jarPath: jarPath,
    files: files,
    scan: extractServerPluginTexts(files),
  );
}

/// 写回结果。
class ServerPluginApplyResult {
  ServerPluginApplyResult({
    required this.filesWritten,
    required this.textsWritten,
    required this.backupPath,
    required this.skipped,
    required this.jarSizeBefore,
    required this.jarSizeAfter,
    this.signedSkipped = false,
  });

  final int filesWritten;
  final int textsWritten;
  final String? backupPath;

  /// 被拒绝写入的条目及原因（占位符不一致 / 译文不含中文）。
  final List<String> skipped;

  final int jarSizeBefore;
  final int jarSizeAfter;

  /// jar 带签名、整包未改写（不是写失败，也不是条目校验被拒）。
  final bool signedSkipped;

  bool get changed => filesWritten > 0;
}

/// 把译文写回插件 jar。
///
/// 默认 [JarBackupMode.copyDisabled]：原 jar 内容整体留一份 `xxx.jar.disabled`，
/// 与原版汉化流程保持一致的「可一键还原」口径。只重写内容真的变了的条目，
/// 其余字节由 [rewriteJarEntries] 复用原压缩数据，不会把 class 解压重压。
ServerPluginApplyResult applyServerPluginTextsToJar(
  String jarPath,
  Iterable<ServerPluginText> texts, {
  JarBackupMode backupMode = JarBackupMode.copyDisabled,
}) {
  final sizeBefore = File(jarPath).lengthSync();
  final scan = scanServerPluginJar(jarPath);
  final skipped = <String>[];
  final updated = applyServerPluginTranslations(
    scan.files,
    texts,
    onSkip: skipped.add,
  );

  final changed = <String, List<int>>{};
  updated.forEach((rel, content) {
    if (scan.files[rel] != content) changed[rel] = utf8.encode(content);
  });
  if (changed.isEmpty) {
    return ServerPluginApplyResult(
      filesWritten: 0,
      textsWritten: 0,
      backupPath: null,
      skipped: skipped,
      jarSizeBefore: sizeBefore,
      jarSizeAfter: sizeBefore,
    );
  }

  final r = rewriteJarEntries(
    jarPath,
    changed,
    backupMode: backupMode,
  );
  if (r.skipped) {
    // 签名 jar：一个字节都不碰，按跳过返回（文案保持英文，避免指纹校验崩溃）。
    // 这里**不**往 skipped 里塞说明：skipped 是「被拒绝写入的条目」清单，
    // 混进一条整包状态说明会让调用方误以为只是某条译文没写进去。
    return ServerPluginApplyResult(
      filesWritten: 0,
      textsWritten: 0,
      backupPath: null,
      skipped: skipped,
      jarSizeBefore: sizeBefore,
      jarSizeAfter: sizeBefore,
      signedSkipped: true,
    );
  }
  final written = texts
      .where((t) =>
          changed.containsKey(t.file) &&
          t.translation.trim().isNotEmpty &&
          t.source != t.translation.trim())
      .length;
  return ServerPluginApplyResult(
    filesWritten: changed.length,
    textsWritten: written,
    backupPath: r.backup,
    skipped: skipped,
    jarSizeBefore: sizeBefore,
    jarSizeAfter: File(jarPath).lengthSync(),
  );
}
