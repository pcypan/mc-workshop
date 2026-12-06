/// KubeJS / CraftTweaker 脚本文案汉化（目录形态）。
///
/// 与 jar 内的硬编码扫描（[hardcoded_scan]）互补：那套面向 jar 条目、
/// 只报告不改代码外的结构；这里面向整合包解包后的 `kubejs/`、`scripts/`
/// **源文件**，按字面量区间精确替换，代码结构、注释、格式一字不动。
///
/// 安全边界（改动前先读）：
/// - 只认「显示文本类方法」的字面量参数，且必须像人话（多词或首字母大写）；
///   `minecraft:stone`、`item.foo.bar` 这类 lang key、路径、URL 一律跳过。
/// - 注释里的字面量不碰（注释掉的代码不该被翻译）。
/// - 高置信方法（`Component.literal` / `Text.literal` / `addTooltip` 等）放行；
///   歧义方法（`name` / `text` / `translate` / `literal` 等）额外要求多词或句末标点。
/// - 回写前校验占位符数量与中文，不合格宁可留英文。
library;

import 'dart:io';

import 'placeholders.dart' show countPlaceholders, hasCjk;

/// 双参形态：第一个参数是键/物品，**第二个**字符串才是给人看的文本。
///
/// CraftTweaker 的 `game.setLocalization("key", "显示文本")`、
/// `mods.jei.JEI.addDescription(<item>, "说明")` 都是这种形状。
const Set<String> scriptSecondArgMethods = {
  'setLocalization',
  'addDescription',
};

/// 高置信：参数几乎一定是给玩家看的文本。
const Set<String> scriptHighConfidenceMethods = {
  'Component.literal',
  'Text.literal',
  'Text.of',
  'addTooltip',
  'withName',
  'setCustomName',
  'displayName',
  'tooltip',
};

/// 歧义：在 JS 里也常用于标识符/键名，需要更严的文本判定。
const Set<String> scriptAmbiguousMethods = {
  'Component.translatable',
  'Component',
  'Text',
  'text',
  'name',
  'translate',
  'literal',
};

const Set<String> _allMethods = {
  ...scriptHighConfidenceMethods,
  ...scriptAmbiguousMethods,
  ...scriptSecondArgMethods,
};

/// 方法名按长度倒序，保证 `Component.literal` 优先于 `Component`。
final List<String> _methodsByLength = _allMethods.toList()
  ..sort((a, b) => b.length.compareTo(a.length));

final RegExp _callRe = RegExp(
  '(?:^|[^\\w])(${_methodsByLength.map(RegExp.escape).join('|')})\\s*\\(\\s*',
);

final RegExp _langKeyRe = RegExp(r'^[a-z][a-z0-9_]*(\.[a-z0-9_]+)+$');
final RegExp _idRe = RegExp(r'^[a-z0-9_.\-]+:[a-z0-9_./\-]+$');

/// 一条脚本待译文案。
class ScriptTextHit {
  ScriptTextHit({
    required this.file,
    required this.method,
    required this.start,
    required this.end,
    required this.quote,
    required this.source,
    this.translation = '',
  });

  final String file;
  final String method;

  /// 字面量内容（不含引号）在文件文本中的区间。
  final int start;
  final int end;

  /// 原引号风格：`'` 或 `"`。
  final String quote;

  final String source;
  String translation;

  bool get isEmpty => translation.trim().isEmpty;

  /// 展示用位置：`方法名 @ 行:列`。
  String get location => '$method @ $line:$column';

  int get line => _line;
  int get column => _column;
  int _line = 0;
  int _column = 0;

  /// 由扫描器填好行/列，便于日志与 UI 定位。
  void locateIn(String text) {
    final idx = start.clamp(0, text.length);
    var line = 1;
    var lastBreak = -1;
    for (var i = 0; i < idx; i++) {
      if (text.codeUnitAt(i) == 0x0A) {
        line++;
        lastBreak = i;
      }
    }
    _line = line;
    _column = idx - lastBreak;
  }
}

class ScriptFileScan {
  ScriptFileScan({required this.path, required this.text, required this.hits});

  final String path;
  final String text;
  final List<ScriptTextHit> hits;

  int get pending => hits.where((h) => h.isEmpty).length;
}

/// 脚本文件是否属于本模块范围（KubeJS `.js` / CraftTweaker `.zs`）。
bool isScriptPath(String path) {
  final lower = path.toLowerCase().replaceAll('\\', '/');
  return lower.endsWith('.js') || lower.endsWith('.zs');
}

/// 扫一个脚本文件；读不了或没有命中就返回空列表。
ScriptFileScan? scanScriptFile(String path) {
  final f = File(path);
  if (!f.existsSync()) return null;
  if (f.lengthSync() > 4 * 1024 * 1024) return null; // 巨型脚本基本不是文案
  final text = f.readAsStringSync();
  final hits = extractScriptTexts(path, text);
  return ScriptFileScan(path: path, text: text, hits: hits);
}

/// 扫目录下的 `kubejs/**/*.js` 与 `scripts/**/*.zs`。
///
/// [root] 传整合包解包目录；若直接传 `kubejs` 目录本身，也会全量递归。
List<ScriptFileScan> scanScriptDir(String root) {
  final dir = Directory(root);
  if (!dir.existsSync()) return const [];
  final out = <ScriptFileScan>[];
  for (final e in dir.listSync(recursive: true, followLinks: false)) {
    if (e is! File) continue;
    final lower = e.path.toLowerCase().replaceAll('\\', '/');
    if (!isScriptPath(lower)) continue;
    final inScope = lower.contains('/kubejs/') ||
        lower.contains('/scripts/') ||
        lower.endsWith('/kubejs/server_scripts');
    if (!inScope) continue;
    try {
      final scan = scanScriptFile(e.path);
      if (scan != null && scan.hits.isNotEmpty) out.add(scan);
    } catch (_) {
      // 单个脚本坏掉不影响整包流水线。
    }
  }
  out.sort((a, b) => a.path.compareTo(b.path));
  return out;
}

/// 从脚本文本里抽可译字面量（纯函数，便于单测）。
List<ScriptTextHit> extractScriptTexts(String path, String text) {
  final hits = <ScriptTextHit>[];
  final commentSpans = _commentSpans(text);
  for (final m in _callRe.allMatches(text)) {
    final method = m.group(1)!;
    // 前缀是 `.` 时，说明这是 `obj.xxx(` 形态：只有自带命名空间的
    // `Component.literal` / `Text.of` 之流、以及 `game.setLocalization`
    // 这种双参方法才放行，`obj.name(` 这类不碰。
    if (m.start < text.length &&
        text[m.start] == '.' &&
        !method.contains('.') &&
        !scriptSecondArgMethods.contains(method)) {
      continue;
    }
    var argStart = m.end;
    if (argStart >= text.length) continue;

    if (scriptSecondArgMethods.contains(method)) {
      // 跳过第一个参数，取第二个字符串字面量作为显示文本。
      final firstQuote = text[argStart];
      if (firstQuote != '"' && firstQuote != "'") {
        // 第一个参数可能是 `<item>` 之类，往后找第一个逗号再取字符串。
        final comma = text.indexOf(',', argStart);
        if (comma < 0) continue;
        argStart = comma + 1;
      } else {
        final firstEnd = _findStringEnd(text, argStart + 1, firstQuote);
        if (firstEnd < 0) continue;
        final comma = text.indexOf(',', firstEnd);
        if (comma < 0) continue;
        argStart = comma + 1;
      }
      while (argStart < text.length &&
          RegExp(r'\s').hasMatch(text[argStart])) {
        argStart++;
      }
      if (argStart >= text.length) continue;
    }

    final quote = text[argStart];
    if (quote != '"' && quote != "'") continue;
    final close = _findStringEnd(text, argStart + 1, quote);
    if (close < 0) continue;
    final literal = text.substring(argStart + 1, close);
    if (!_isTranslatableLiteral(literal, method)) continue;
    if (_inComment(argStart, commentSpans)) continue;
    final hit = ScriptTextHit(
      file: path,
      method: method,
      start: argStart + 1,
      end: close,
      quote: quote,
      source: literal,
    )..locateIn(text);
    hits.add(hit);
  }
  return hits;
}

bool _isTranslatableLiteral(String literal, String method) {
  final v = literal.trim();
  if (v.isEmpty || v.length > 300) return false;
  if (!RegExp(r'[A-Za-z]').hasMatch(v)) return false;
  if (hasCjk(v)) return false;
  if (v.contains('\\')) return false; // 转义/正则/路径
  if (v.contains('{') || v.contains('}')) return false;
  if (v.contains('://')) return false;
  if (v.startsWith('/') || v.startsWith('#') || v.startsWith('@')) return false;
  if (_idRe.hasMatch(v)) return false; // minecraft:stone
  if (_langKeyRe.hasMatch(v)) return false; // item.foo.bar（lang key）
  if (RegExp(r'\.(json|png|jpg|class|toml|txt|js|zs|nbt|snbt|ogg|md)$',
          caseSensitive: false)
      .hasMatch(v)) {
    return false;
  }
  final words = v.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
  final capitalized = RegExp(r'^[A-Z]').hasMatch(v);
  final endsSentence = RegExp(r'[.!?:]$').hasMatch(v);

  if (scriptHighConfidenceMethods.contains(method)) {
    // 高置信方法：多词、首字母大写，或句末标点，三者有其一。
    return words >= 2 || (capitalized && v.length >= 3) || endsSentence;
  }
  // 歧义方法：至少两个词或句末标点，单字（哪怕是 Welcome）一律不碰——
  // JS 里 `name("foo")` 十有八九是标识符而不是文案。
  return words >= 2 || endsSentence;
}

int _findStringEnd(String text, int from, String quote) {
  var i = from;
  while (i < text.length) {
    final ch = text[i];
    if (ch == '\\') {
      i += 2;
      continue;
    }
    if (ch == quote) return i;
    if (ch == '\n') return -1; // 不带反引号的多行字符串：视为越界
    i++;
  }
  return -1;
}

/// 注释区间：`//` 到行尾、`/* */` 块注释（粗略但足够挡住注释掉的代码）。
List<(int, int)> _commentSpans(String text) {
  final spans = <(int, int)>[];
  var i = 0;
  String? quote;
  while (i < text.length) {
    final ch = text[i];
    if (quote != null) {
      if (ch == '\\') {
        i += 2;
        continue;
      }
      if (ch == quote) quote = null;
      i++;
      continue;
    }
    if (ch == '"' || ch == "'" || ch == '`') {
      quote = ch;
      i++;
      continue;
    }
    if (ch == '/' && i + 1 < text.length) {
      final next = text[i + 1];
      if (next == '/') {
        final end = text.indexOf('\n', i);
        spans.add((i, end < 0 ? text.length : end));
        i = end < 0 ? text.length : end;
        continue;
      }
      if (next == '*') {
        final end = text.indexOf('*/', i + 2);
        spans.add((i, end < 0 ? text.length : end + 2));
        i = end < 0 ? text.length : end + 2;
        continue;
      }
    }
    i++;
  }
  return spans;
}

bool _inComment(int offset, List<(int, int)> spans) {
  for (final (s, e) in spans) {
    if (offset >= s && offset < e) return true;
  }
  return false;
}

class ScriptApplyResult {
  ScriptApplyResult({
    required this.textsWritten,
    required this.filesWritten,
    required this.skipped,
    required this.backupPaths,
  });

  final int textsWritten;
  final int filesWritten;
  final List<String> skipped;
  final List<String> backupPaths;

  bool get changed => filesWritten > 0;
}

/// 把译文写回脚本文件，首次写入前留 `xxx.js.bak`。
///
/// 占位符数量变化或译文不含中文的条目会被跳过（宁可留英文，也不能让
/// 脚本里的 `%s` / `{}` 少一个导致运行时报错）。
ScriptApplyResult applyScriptTextsToFile(
  String path,
  Iterable<ScriptTextHit> hits, {
  void Function(String reason)? onSkip,
}) {
  final f = File(path);
  final original = f.readAsStringSync();
  final skipped = <String>[];
  final usable = <ScriptTextHit>[];
  for (final h in hits) {
    final zh = h.translation.trim();
    if (zh.isEmpty) continue;
    if (countPlaceholders(zh) != countPlaceholders(h.source)) {
      skipped.add('占位符不一致：${h.location}');
      onSkip?.call('占位符不一致：${h.location}');
      continue;
    }
    if (!hasCjk(zh)) {
      skipped.add('译文不含中文：${h.location}');
      onSkip?.call('译文不含中文：${h.location}');
      continue;
    }
    usable.add(h);
  }
  if (usable.isEmpty) {
    return ScriptApplyResult(
      textsWritten: 0,
      filesWritten: 0,
      skipped: skipped,
      backupPaths: const [],
    );
  }

  // 从后往前替换，避免前面的替换影响后面的偏移。
  usable.sort((a, b) => b.start.compareTo(a.start));
  var out = original;
  for (final h in usable) {
    if (h.start < 0 || h.end > out.length) continue;
    final escaped = _escapeForQuote(h.translation.trim(), h.quote);
    out = '${out.substring(0, h.start)}$escaped${out.substring(h.end)}';
  }

  final backupPaths = <String>[];
  if (out != original) {
    final bak = File('$path.bak');
    if (!bak.existsSync()) bak.writeAsStringSync(original);
    backupPaths.add(bak.path);
    f.writeAsStringSync(out);
  }
  return ScriptApplyResult(
    textsWritten: out == original ? 0 : usable.length,
    filesWritten: out == original ? 0 : 1,
    skipped: skipped,
    backupPaths: backupPaths,
  );
}

/// 按原引号风格转义：单引号里转义 `'` 与 `\`，双引号里转义 `"` 与 `\`。
String _escapeForQuote(String zh, String quote) {
  final backslashed = zh.replaceAll(r'\', r'\\');
  if (quote == "'") return backslashed.replaceAll("'", r"\'");
  return backslashed.replaceAll('"', r'\"');
}

/// 用 `.bak` 还原脚本。
(bool, String) restoreScriptBackup(String path) {
  final bak = File('$path.bak');
  if (!bak.existsSync()) return (false, '没有找到 $path.bak');
  try {
    bak.copySync(path);
    return (true, '已还原 ${path.split(RegExp(r'[\\/]')).last}（备份保留）');
  } catch (e) {
    return (false, '$e');
  }
}
