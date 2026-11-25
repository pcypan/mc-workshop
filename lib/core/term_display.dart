// 词库列表的「显示层」文本处理。
//
// 只决定词条在界面上看起来是什么样：过长的英文 / 中文压成「开头…结尾」，
// 换行折叠成空格。绝不写回词库、绝不改动用于搜索、编辑、翻译、自检、
// 落盘的原始字符串。调用方（glossary_tab.dart）只在渲染 ListTile 的
// title / subtitle 时使用这里的返回值。

/// 超过这个长度（Unicode 码点数）才做中间省略。
const int kTermDisplayMaxRunes = 56;

/// 省略后保留的开头字符数。
const int kTermDisplayHeadRunes = 24;

/// 省略后保留的结尾字符数。
const int kTermDisplayTailRunes = 14;

/// 中间部分的省略标记。
const String kTermEllipsis = '…';

/// 是否存在需要折叠的字符：真实控制字符，或字面量 `\n` `\r` `\t` 序列。
/// 绝大多数词条都不含这些字符，走此快路径可完全跳过 StringBuffer、
/// 正则编译与临时字符串分配（词库上万条、滚动时每行调用 4 次）。
bool _needsFlatten(String text) {
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (_isControl(c)) return true;
    if (c == 0x5C && i + 1 < text.length) {
      final n = text.codeUnitAt(i + 1);
      if (n == 0x6E || n == 0x72 || n == 0x74) return true; // n / r / t
    }
  }
  return false;
}

bool _isControl(int c) =>
    c == 0x09 || c == 0x0A || c == 0x0B || c == 0x0C || c == 0x0D;

/// 把真实换行 / 制表符，以及词条里以字面量形式出现的 `\n` `\r` `\t`
/// 折叠成空格，避免一条超长词条把列表行撑成多行。
///
/// 「等长」是关键：搜索命中高亮按原文算出的下标要在显示串上切片，
/// 长度变了就会串位甚至越界。这里每个控制字符换成一个空格，
/// 两个字符的反斜杠序列换成两个空格，前后长度严格一致。
///
/// 与旧实现（StringBuffer 折叠 + `replaceAllMapped(RegExp(r'\\[nrt]'))`）
/// 逐字等价，只是不再每次调用都编译正则；见 test/term_display_test.dart。
String flattenTermForDisplay(String text) {
  if (!_needsFlatten(text)) return text;
  final buf = StringBuffer();
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if (_isControl(c)) {
      buf.write(' ');
      continue;
    }
    // 字面量 \n / \r / \t：两个字符换成两个空格，长度不变。
    // 注意必须在控制字符折叠「之后」判断（旧实现先折叠再跑正则）：
    // 反斜杠后面若是真实换行，会被折成空格，此时不应再匹配。
    if (c == 0x5C && i + 1 < text.length) {
      final n = text.codeUnitAt(i + 1);
      if (n == 0x6E || n == 0x72 || n == 0x74) {
        buf.write('  ');
        i++;
        continue;
      }
    }
    // 按 UTF-16 code unit 逐字写回，代理对原样保留，不会被拆坏。
    buf.writeCharCode(c);
  }
  return buf.toString();
}

/// 首尾保留、中间省略：超过 [maxRunes] 时返回
/// `前 headRunes 个字符 + … + 后 tailRunes 个字符`。
///
/// 按 Unicode 码点（runes）切分，中文、emoji 都不会被切出半个代理项。
/// [raw] 本身不会被修改（Dart 字符串不可变）。
String elideTermMiddle(
  String raw, {
  int maxRunes = kTermDisplayMaxRunes,
  int headRunes = kTermDisplayHeadRunes,
  int tailRunes = kTermDisplayTailRunes,
}) {
  final flat = flattenTermForDisplay(raw);
  final units = flat.runes.toList();
  if (units.length <= maxRunes || headRunes + tailRunes >= units.length) {
    return flat;
  }
  final head = String.fromCharCodes(units.sublist(0, headRunes));
  final tail =
      String.fromCharCodes(units.sublist(units.length - tailRunes));
  return '$head$kTermEllipsis$tail';
}

/// 列表用的显示文本。[compact] 为 false 时只折叠换行、不做省略。
String termDisplayText(String raw, {required bool compact}) =>
    compact ? elideTermMiddle(raw) : flattenTermForDisplay(raw);

/// 鼠标悬停时展示的全文预览。超长时截断，避免弹出一个巨大的 Tooltip。
String termFullPreview(String raw, {String label = '', int maxRunes = 320}) {
  final flat = flattenTermForDisplay(raw);
  final units = flat.runes.toList();
  final prefix = label.isEmpty ? '' : '$label：';
  if (units.length <= maxRunes) return '$prefix$flat';
  final head = String.fromCharCodes(units.sublist(0, maxRunes));
  return '$prefix$head$kTermEllipsis'
      '（共 ${units.length} 字，编辑框内可查看完整内容）';
}

/// 全角字符（CJK / 全角标点 / 常见 emoji）按 2 个英文字符宽度估算。
bool _isWideRune(int r) =>
    (r >= 0x1100 && r <= 0x115F) ||
    (r >= 0x2E80 && r <= 0xA4CF) ||
    (r >= 0xAC00 && r <= 0xD7A3) ||
    (r >= 0xF900 && r <= 0xFAFF) ||
    (r >= 0xFE10 && r <= 0xFE6F) ||
    (r >= 0xFF00 && r <= 0xFF60) ||
    (r >= 0xFFE0 && r <= 0xFFE6) ||
    (r >= 0x1F300 && r <= 0x1FAFF);

/// 按列表行实际可用像素宽度决定首尾保留多少字符：
/// 窗口拉宽就多显示、拉窄就少显示；中文按 2 倍字宽折算。
String elideTermMiddleForWidth(
  String raw, {
  required double availableWidth,
  double unitWidth = 7.2,
  int minUnits = 32,
  int maxUnits = 140,
}) {
  final flat = flattenTermForDisplay(raw);
  final runes = flat.runes.toList();
  final widths = [for (final r in runes) _isWideRune(r) ? 2 : 1];
  var capacity = (availableWidth / unitWidth).floor();
  if (capacity < minUnits) capacity = minUnits;
  if (capacity > maxUnits) capacity = maxUnits;
  final total = widths.fold(0, (a, b) => a + b);
  if (total <= capacity) return flat;

  final budget = capacity - 1; // 省略号本身占 1 个单位
  final headBudget = (budget * 0.6).floor();
  final tailBudget = budget - headBudget;
  var hi = 0;
  var hw = 0;
  while (hi < runes.length && hw + widths[hi] <= headBudget) {
    hw += widths[hi];
    hi++;
  }
  var ti = runes.length;
  var tw = 0;
  while (ti > hi && tw + widths[ti - 1] <= tailBudget) {
    tw += widths[ti - 1];
    ti--;
  }
  if (hi == 0 || ti >= runes.length || hi >= ti) {
    // 极窄窗口等边界情况交给固定阈值版本，保证首尾不重叠、不空串。
    return elideTermMiddle(flat);
  }
  final head = String.fromCharCodes(runes.sublist(0, hi));
  final tail = String.fromCharCodes(runes.sublist(ti));
  return '$head$kTermEllipsis$tail';
}

/// 检索时只展示命中位置附近的片段，两端补省略号，避免命中长句又把列表撑开。
/// 返回值一定包含查询词本身，调用方的高亮逻辑仍可直接在片段上匹配。
/// 这一侧没有命中时（例如英文行是因中文译文命中而显示）退回常规首尾省略。
String termSearchSnippet(
  String raw, {
  required String query,
  required bool regex,
  double availableWidth = 0,
  int beforeRunes = 14,
  int afterRunes = 22,
}) {
  final flat = flattenTermForDisplay(raw);
  var hitStart = -1;
  var hitEnd = -1;
  if (query.isNotEmpty) {
    if (regex) {
      try {
        final m = RegExp(query, caseSensitive: false).firstMatch(flat);
        if (m != null) {
          hitStart = m.start;
          hitEnd = m.end;
        }
      } catch (_) {}
    } else {
      hitStart = flat.toLowerCase().indexOf(query.toLowerCase());
      if (hitStart >= 0) hitEnd = hitStart + query.length;
    }
  }
  if (hitStart < 0) {
    return availableWidth > 0
        ? elideTermMiddleForWidth(flat, availableWidth: availableWidth)
        : elideTermMiddle(flat);
  }
  final runes = flat.runes.toList();
  // Dart 的 String 下标是 UTF-16 code unit，换算成 rune 下标后再切片，
  // 否则含中文 / emoji 时会把代理对切坏。
  final s = flat.substring(0, hitStart).runes.length;
  final e = flat.substring(0, hitEnd).runes.length;
  var start = s - beforeRunes;
  if (start < 0) start = 0;
  var end = e + afterRunes;
  if (end > runes.length) end = runes.length;
  if (end <= start) {
    end = start + 1;
    if (end > runes.length) end = runes.length;
  }
  final mid = String.fromCharCodes(runes.sublist(start, end));
  final lead = start > 0 ? kTermEllipsis : '';
  final trail = end < runes.length ? kTermEllipsis : '';
  return '$lead$mid$trail';
}
