/// 占位符 / 颜色码保护：翻译时必须原样保留，不能改动。
///
/// 移植自 Python 版 `mc_localizer_core.py` 的 PLACEHOLDER_RE / count_placeholders /
/// check_translation_keeps_placeholders。
library;

/// 占位符 / 颜色码匹配。
///
/// 覆盖 Java Formatter 常见形式：
/// - 普通：`%s` `%d` `%f` `%x` `%o` `%c` `%b` `%e` `%g` `%a` `%%`
/// - 带宽度/精度：`%.2f` `%10s` `%-5d`（宽度/精度用 `.` `数字` `-` `+` ` ` `#` `0`）
/// - 带位置序号：`%1$s` `%2$d` `%1$.2f`（Money/语序调整常见）
/// - 颜色码：`§x`、`\u00a7x`
/// - 命名占位符：`{0}` `{name}`（Minecraft 翻译键常用）
// 注意：flags 不含空格字面量，否则「100% done」里的「% d」会被误判为
// %d 占位符（自然文本里「% 」比 Java 的空格 flag 常见得多）。
const String _specPattern =
    r'%(?:[0-9]+\$)?[-+#0]*[0-9]*(?:\.[0-9]+)?[sdboxXeEfgGaAcCh%]';
const String _namedPattern = r'\{[0-9]+\}|\{[a-zA-Z_][a-zA-Z0-9_.]*\}';

final RegExp placeholderRe = RegExp(
  '($_specPattern|\\u00a7.|$_namedPattern)',
);

/// 仅格式指示符（不含 `§` 颜色码）。
///
/// 用于判断「替换是否引入了新的实参引用」：`§r` 这类复位码加进去无害，
/// 而多出 `%d` / `%2$s` 会让下游 Formatter 因缺参抛异常。
final RegExp formatSpecRe = RegExp('($_specPattern|$_namedPattern)');

/// 提取文本中的格式指示符（多重集）。
List<String> formatSpecs(String text) =>
    formatSpecRe.allMatches(text).map((m) => m.group(0)!).toList();

/// 统计文本中的占位符数量
int countPlaceholders(String? text) {
  if (text == null || text.isEmpty) return 0;
  return placeholderRe.allMatches(text).length;
}

/// 校验译文是否原样保留了原文中的占位符/颜色码。返回问题列表（为空表示 OK）。
///
/// 早先版本把译文匹配结果收进 `Set` 后只做 src⊆dst 单向判断，存在三个漏洞：
///   1. 原文无占位符时循环体不执行，译文可随意新增 %s/%d/§x 并直接通过；
///   2. `Set` 会折叠重复项，原文两个 `%s` 而译文只有一个也查不出来；
///   3. 从不检查译文多出的占位符。
/// 现改为双向比对 + 数量一致。
///
/// 但「逐字相等」会误杀一类完全合法的翻译：Java 格式化允许用带位置的
/// `%2$s %1$s` 调换实参顺序（很多语种语序与英文相反，必须调换）。
/// 因此比对基准取「转换类型」（`%1$s` 与 `%s` 同属 `%s`），同时单独校验
/// 位置序号不得超过原文实参数量——那才是真正会导致格式化抛异常的情形。
List<String> checkTranslationKeepsPlaceholders(String? src, String? dst) {
  final srcTokens = placeholderRe
      .allMatches(src ?? '')
      .map((m) => m.group(0)!)
      .toList();
  final dstTokens = placeholderRe
      .allMatches(dst ?? '')
      .map((m) => m.group(0)!)
      .toList();

  final posRe = RegExp(r'^%([0-9]+)\$(.*)$');

  /// 归一化「类型」：`%1$s` → `%s`；其余原样（§a、{0}、{name} 等无位置概念）。
  String typeOf(String t) {
    final m = posRe.firstMatch(t);
    return m == null ? t : '%${m.group(2)}';
  }

  /// 位置序号（1 起）；非位置式占位符返回 null。
  int? indexOf(String t) => int.tryParse(posRe.firstMatch(t)?.group(1) ?? '');

  final problems = <String>[];

  // 多个 token 可能归一到同一类型（%1$s 与 %s 都是 %s），
  // 所以按类型计数，并在报错时挑一个「未被抵消」的原始 token 作展示。
  final srcCount = <String, int>{};
  final srcSample = <String, String>{};
  for (final t in srcTokens) {
    final ty = typeOf(t);
    srcCount[ty] = (srcCount[ty] ?? 0) + 1;
    srcSample.putIfAbsent(ty, () => t);
  }
  final dstCount = <String, int>{};
  final dstSample = <String, String>{};
  for (final t in dstTokens) {
    final ty = typeOf(t);
    dstCount[ty] = (dstCount[ty] ?? 0) + 1;
    dstSample.putIfAbsent(ty, () => t);
  }

  // 方向一：原文有、译文不足（占位符被吞掉或数量变少）
  for (final ty in srcCount.keys) {
    final have = dstCount[ty] ?? 0;
    final need = srcCount[ty]!;
    if (have < need) {
      final sample = srcSample[ty]!;
      problems.add(have == 0 ? '缺少 $sample' : '数量不一致 $sample（原文 $need 个，译文 $have 个）');
    }
  }

  // 方向二：译文有、原文不够（凭空新增格式指示符，下游格式化会出错）
  for (final ty in dstCount.keys) {
    final have = dstCount[ty]!;
    final need = srcCount[ty] ?? 0;
    if (have > need) {
      problems.add('多出 ${dstSample[ty]}');
    }
  }

  // 方向三：位置序号越界。原文消耗的实参数量 = token 数与其最大序号取大者。
  var srcArity = srcTokens.length;
  for (final t in srcTokens) {
    final i = indexOf(t);
    if (i != null && i > srcArity) srcArity = i;
  }
  final badIndex = <String>{};
  for (final t in dstTokens) {
    final i = indexOf(t);
    if (i != null && i > srcArity && badIndex.add(t)) {
      problems.add('引用越界 $t（原文最多 $srcArity 个实参）');
    }
  }

  return problems;
}

/// 是否含中日韩字符（用于判断文本是否已是中文）
bool hasCjk(String text) {
  return RegExp(r'[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]').hasMatch(text);
}
