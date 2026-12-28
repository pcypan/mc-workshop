/// 术语表：加载/保存/精确预填/模糊子短语替换/回填。
///
/// 移植自 Python 版 `mc_localizer_core.py` 的 load_glossary / save_glossary /
/// apply_glossary / apply_glossary_fuzzy / merge_translations_into_glossary。
library;

import 'dart:convert';
import 'dart:io';

import 'async_env.dart';
import 'builtin_glossary.dart';
import 'cfpa_builtin_glossary.dart';
import 'delta_builtin_glossary.dart';
import 'glossary_audit.dart';
import 'i18ndict_builtin_glossary.dart';
import 'mc1710_builtin_glossary.dart';
import 'mixed_lang.dart';
import 'placeholders.dart' show formatSpecs;

/// 合并「内置词库 + CFPA 标准词库 + MC1.7.10 补全 + i18n-dict 标准词库
/// + 增量补丁 + 用户词库」，优先级依次升高。
///
/// [userGlossary] 用户自学习词库 {英文: 中文}；[ignore] 英文键集合，
/// 命中则跳过对应内置词条（用户「忽略」的内置词，对内置各层都生效）。
/// 返回新 dict，不修改入参。内置词库不会被写入用户的 glossary.json。
/// 翻译时的首选入口：applyGlossary / batch_export 都应以本函数结果为准。
///
/// 合并顺序：基础内置词库 → CFPA 标准译名 → MC1.7.10 补全 → i18n-dict 标准译名
/// → 增量补丁（新生态） → 用户词库（用户词库最高）。
/// CFPA 数据来自 CC BY-NC-SA 4.0 社区项目，MC1.7.10 数据来自 M3MEMonster 仓库，
/// i18n-dict 数据来自 VM汉化组（均为 CC BY-NC-SA 4.0），详见对应 builtin_glossary.dart
/// 头注释；增量补丁三源与协议见 delta_builtin_glossary.dart 头注释。
Map<String, String> getEffectiveGlossary(
  Map<String, String> userGlossary, {
  Set<String> ignore = const {},
}) {
  // 无用户词、无忽略时直接返回预合并常量，避免每次复制数十万级词条。
  if (userGlossary.isEmpty && ignore.isEmpty) return _builtinEffective;
  final merged = <String, String>{..._builtinEffective};
  for (final k in ignore) {
    merged.remove(k);
  }
  merged.addAll(userGlossary);
  return merged;
}

/// 在后台 isolate 里合并生效词库（内置五层 + 用户词库 - 忽略）。
///
/// 内置五层预合并（约 46 万条）首次构建实测约 0.8~1.0s，再叠加 18 万条用户词
/// 约 0.2s；放在主 isolate 上会让窗口冻结一秒多。放后台 isolate 做，
/// 回传合并好的 Map 实测约 85ms。注意每个新 isolate 都要自己构建一次内置合并，
/// 所以这个函数适合「构建一次、结果长期缓存」的场景（见 AppConfig 的词库预热）。
Future<Map<String, String>> getEffectiveGlossaryInIsolate(
  Map<String, String> userGlossary, {
  Set<String> ignore = const {},
}) {
  // widget 测试的 FakeAsync zone 中真实 isolate 永不完成，回退同步执行。
  return runCpuTask(() => getEffectiveGlossary(userGlossary, ignore: ignore));
}

/// 基础内置 + CFPA 标准译名 + MC1.7.10 补全 + i18n-dict 标准译名的预合并结果
/// （只读约定：勿修改）。
/// 顶层合并只做一次，后续 getEffectiveGlossary 直接在它上面叠加用户词库。
/// 合并顺序即 Map 展开顺序：后写的覆盖先写的（MC1.7.10/i18n-dict 只补 CFPA
/// 没有的 key，因此实际几乎不覆盖 CFPA）。
final Map<String, String> _builtinEffective = Map.unmodifiable({
  ...builtinGlossary,
  ...cfpaBuiltinGlossary,
  ...mc1710BuiltinGlossary,
  ...i18ndictBuiltinGlossary,
  ...deltaBuiltinGlossary,
});

/// 内置各层合并去重后的条数（基础 + CFPA + MC1.7.10 + i18n-dict + 增量补丁）。
/// 启动页只需要显示一个数字，用本常量即可，绝不为计数去实例化数十万级 Map。
/// 若更新内置词库内容，必须同步刷新本值（有 test 断言兜底）。
/// 2026-12-08 实测：100410（基础+CFPA）+ 64189（MC1.7.10 补全）+ 265291
/// （i18n-dict 补全，与前三层零重叠）= 429890。
/// 2026-12-22 叠加增量补丁 30145（只收前四层没有的 key）= 460035。
const int kBuiltinEffectiveGlossaryCount = 460035;

/// 只算「生效词条数」，不构造合并 Map。
///
/// 术语表状态栏只需要一个数字，原先调用 [getEffectiveGlossary].length 会
/// 复制 10 万条内置词条再叠加用户词（实测 3.9 万用户词时 190ms）。
/// 本函数只遍历用户词与忽略集，复杂度 O(用户词 + 忽略集)。
///
/// 语义与 `getEffectiveGlossary(user, ignore: ignore).length` 完全一致：
/// 忽略只作用于内置词条，用户词会覆盖同键的内置词（即使该键被忽略，
/// 用户词仍会把词条加回来）。
int effectiveGlossaryCount(
  Map<String, String> userGlossary, {
  Set<String> ignore = const {},
}) {
  // 只查各 const 源 Map，不触发 _builtinEffective（数十万条合并 Map）的构造。
  bool inBuiltin(String k) =>
      builtinGlossary.containsKey(k) ||
      cfpaBuiltinGlossary.containsKey(k) ||
      mc1710BuiltinGlossary.containsKey(k) ||
      i18ndictBuiltinGlossary.containsKey(k) ||
      deltaBuiltinGlossary.containsKey(k);
  var count = kBuiltinEffectiveGlossaryCount;
  for (final k in userGlossary.keys) {
    if (!inBuiltin(k)) count++;
  }
  for (final k in ignore) {
    if (!userGlossary.containsKey(k) && inBuiltin(k)) {
      count--;
    }
  }
  return count < 0 ? 0 : count;
}

/// 词库来源条数快照，供 UI 一处展示，避免各页重复拼装口径。
class GlossarySourceCounts {
  /// 移植自 Python 版的基础内置词库条数。
  final int baseBuiltin;

  /// CFPA 社区标准词库原始条数（可能与基础内置有重叠）。
  final int cfpaBuiltin;

  /// MC1.7.10 补全词库原始条数（已过滤 CFPA 已有 key）。
  final int mc1710Builtin;

  /// i18n-dict 标准词库原始条数（已过滤 CFPA/MC1.7.10 已有 key）。
  final int i18ndictBuiltin;

  /// 增量补丁层原始条数（只含前四层没有的 key，新生态模组专用）。
  final int deltaBuiltin;

  /// 内置各层按英文键去重合并后的条数。
  final int mergedBuiltin;

  /// 用户词库条数。
  final int user;

  /// 用户忽略的内置词条数。
  final int ignored;

  /// 实际参与翻译的生效条数。
  final int effective;

  const GlossarySourceCounts({
    required this.baseBuiltin,
    required this.cfpaBuiltin,
    required this.mc1710Builtin,
    required this.i18ndictBuiltin,
    required this.deltaBuiltin,
    required this.mergedBuiltin,
    required this.user,
    required this.ignored,
    required this.effective,
  });
}

/// 只读取 `.length` 与调用 O(用户词+忽略集) 的计数函数，绝不复制十几万级 Map。
GlossarySourceCounts glossarySourceCounts(
  Map<String, String> userGlossary, {
  Set<String> ignore = const {},
}) {
  return GlossarySourceCounts(
    baseBuiltin: builtinGlossary.length,
    cfpaBuiltin: cfpaBuiltinGlossary.length,
    mc1710Builtin: mc1710BuiltinGlossary.length,
    i18ndictBuiltin: i18ndictBuiltinGlossary.length,
    deltaBuiltin: deltaBuiltinGlossary.length,
    mergedBuiltin: kBuiltinEffectiveGlossaryCount,
    user: userGlossary.length,
    ignored: ignore.length,
    effective: effectiveGlossaryCount(userGlossary, ignore: ignore),
  );
}

/// 加载术语库 JSON，返回 {英文: 中文}。文件不存在/损坏返回空（损坏时备份）。
Map<String, String> loadGlossary(String path) {
  if (path.isEmpty || !File(path).existsSync()) return {};
  try {
    final raw = File(path).readAsStringSync();
    final data = jsonDecode(raw);
    if (data is Map) {
      final out = <String, String>{};
      data.forEach((k, v) {
        final s = '$v'.trim();
        if (s.isNotEmpty) out['$k'] = s;
      });
      return out;
    }
  } catch (_) {
    // 损坏时备份原文件（不静默丢弃）
    try {
      File(path)
          .copySync('$path.corrupt.${DateTime.now().millisecondsSinceEpoch}');
    } catch (_) {}
  }
  return {};
}

/// 保存术语库（按英文排序，便于查看与 diff）
void saveGlossary(String path, Map<String, String> glossary) {
  final sortedKeys = glossary.keys.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  final ordered = {for (final k in sortedKeys) k: glossary[k]};
  File(path)
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(ordered));
}

/// 用术语库对 flat 做整句精确预填。
/// 返回 (prefilled, remaining)：prefilled={键:中文}精确命中；remaining=待翻译。
(Map<String, String>, Map<String, String>) applyGlossary(
  Map<String, String> flat,
  Map<String, String> glossary,
) {
  final prefilled = <String, String>{};
  final remaining = <String, String>{};
  flat.forEach((k, en) {
    final zh = glossary[en];
    if (zh != null && zh.trim().isNotEmpty) {
      prefilled[k] = zh.trim();
    } else {
      remaining[k] = en;
    }
  });
  return (prefilled, remaining);
}

/// 术语表预填（精确 + 可选模糊子短语替换）。
///
/// 返回 (prefilled, remaining, fuzzyKeys)：
///   - prefilled: 精确命中或模糊替换成功且占位符完整
///   - remaining: 需要真正翻译
///   - fuzzyKeys: 由「模糊替换」凑出来的键（非整句精确命中）
/// [termTypes] 限定哪些类型的词条参与模糊替换（单词 / 短语）。
/// 传 null 表示全部参与，与历史行为完全一致；精确匹配始终不受此限制。
(Map<String, String>, Map<String, String>, Set<String>) applyGlossaryFuzzy(
  Map<String, String> flat,
  Map<String, String> glossary, {
  bool useFuzzy = true,
  int minLen = 3,
  Set<GlossaryTermType>? termTypes,
}) {
  final prefilled = <String, String>{};
  final remaining = <String, String>{};
  final fuzzy = <String>{};
  // 索引按「词库实例 + 参数」缓存：批量汉化 20 个 jar 共用同一个词库，
  // 旧实现每个 jar 都重建 10 万条索引（实测 ~190ms × 20 = 3.8s 主线程冻结，
  // Windows 会判定「未响应」）。词库换实例（用户改词库后重合并）自然失效。
  final index = useFuzzy && glossary.isNotEmpty
      ? _fuzzyIndexFor(glossary, minLen, termTypes)
      : null;
  flat.forEach((k, en) {
    final zh = glossary[en];
    if (zh != null && zh.trim().isNotEmpty) {
      prefilled[k] = zh.trim();
      return;
    }
    // 原文里没有任何 ASCII 字母 = 它已经是中文，不需要翻译。
    // 国内作者的模组常把中文直接写进 en_us.json（如 `南疆服饰.紫苑  衣袍`），
    // 这类条目一旦进模糊替换就会**未经授权改动原文**：收尾的 `_cjkSpaces`
    // 会抹掉刻意排版的空格（`紫苑  衣袍` → `紫苑衣袍`），词库里的半角标点
    // 条目还会把 `:` 换成 `：`。原样预填，一个字符都不动。
    // 空串 / 纯空白例外：那不是「已是中文」，是没内容，不能产出空译文。
    if (!_hasAsciiLetter(en)) {
      if (en.trim().isEmpty) {
        remaining[k] = en;
        return;
      }
      prefilled[k] = en;
      return;
    }
    if (index != null && !index.isEmpty) {
      final fuzzyZh = index.replace(en);
      // 半翻拦截：模糊替换只是「把认识的词换成中文」，没命中的部分原样留着。
      // 只要输出里还残留英文单词，就说明这句只译了一半，**不能**当译文写盘，
      // 必须退回待译队列交给真正的翻译引擎。判据见 mixed_lang.dart 的
      // isPrefillUsable（覆盖度 + 相邻重复形态，两条都在那里）。
      //
      // 这里刻意用「覆盖度」判据而非「性质」判据：模糊替换本身没有翻译能力，
      // 它拼不出完整句子，所以对 leftover 只能零容忍。实测 8,541 条真实模组
      // 语言文件中，按旧判据放行的 407 条预填里有 206 条是半成品
      // （`Manage Waystones` → `Manage 传送石碑`、`Idle Timeout` → `空闲 Timeout`）。
      if (fuzzyZh != en && isPrefillUsable(fuzzyZh)) {
        prefilled[k] = fuzzyZh;
        fuzzy.add(k);
        return;
      }
    }
    remaining[k] = en;
  });
  return (prefilled, remaining, fuzzy);
}

/// 文本中是否含 ASCII 字母（a-z / A-Z）。
///
/// 用来判定「这段原文还需不需要翻译」：不含字母的文本（纯中文、纯数字、
/// 纯符号）没有可翻译内容，模糊替换对它只有破坏性。
bool _hasAsciiLetter(String text) {
  for (var i = 0; i < text.length; i++) {
    final c = text.codeUnitAt(i);
    if ((c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A)) return true;
  }
  return false;
}

/// 用 [zh] 替换 [term] 时，是否引入了 [term] 里不存在的格式指示符。
///
/// 比较多重集而非集合：`%s` 变 `%s %s` 属于「多出一个」，
/// 同样会在实参不足时抛异常。
bool _introducesFormatSpec(String term, String zh) {
  final srcCount = <String, int>{};
  for (final t in formatSpecs(term)) {
    srcCount[t] = (srcCount[t] ?? 0) + 1;
  }
  for (final t in formatSpecs(zh)) {
    final left = srcCount[t] ?? 0;
    if (left <= 0) return true; // 该指示符在原文片段中根本不存在
    srcCount[t] = left - 1;
  }
  return false;
}

/// 词边界字符：字母 / 数字 / 下划线（与原正则的 [a-zA-Z0-9_] 一致）。
bool _isWordCu(int cu) =>
    (cu >= 48 && cu <= 57) ||
    (cu >= 65 && cu <= 90) ||
    (cu >= 97 && cu <= 122) ||
    cu == 95;

/// 中文与中文之间的多余空格（如「铁 工作台」→「铁工作台」），只编译一次。
final RegExp _cjkSpaces = RegExp(
  r'(?<=[\u4e00-\u9fff])[ \t]+(?=[\u4e00-\u9fff])',
);

/// 颜色修饰前缀 → 作颜色前缀时的译名。
///
/// 词条级替换没有上下文，而 `Dark` 单独收录的译名是「黑暗」，于是
/// `Dark Gray` 被逐词拼成「黑暗灰色」。颜色是封闭集（MC 16 色 + 旧版少数
/// 别名），与其让词库逐条枚举组合（新颜色一加就漏），不如按规则派生：
/// 这几个词作颜色前缀时语义固定（深 / 浅 / 淡 / 亮）。
const _colorPrefix = <String, String>{
  'Dark': '深',
  'Light': '浅',
  'Pale': '淡',
  'Deep': '深',
  'Bright': '亮',
};

/// 颜色词（MC 16 色 + `Aqua` 这个 1.16 前的旧名）。
const _colorWords = <String>[
  'White',
  'Orange',
  'Magenta',
  'Light Blue',
  'Yellow',
  'Lime',
  'Pink',
  'Gray',
  'Light Gray',
  'Cyan',
  'Purple',
  'Blue',
  'Brown',
  'Green',
  'Red',
  'Black',
  'Aqua',
];

/// 颜色词作「颜色名」时的译名例外。
///
/// 词库按通用语境收录：`Aqua` 的通用义是「水」，但作颜色名时它对应的是
/// MC 1.16 之前的 Aqua（现名 Cyan），应译「青色」。其余 16 色的词库译名
/// 已是标准译法，直接沿用。
const _colorNameOverride = <String, String>{'Aqua': '青色'};

/// 把 `<颜色修饰词> <颜色>` 的组合派生成词条，返回含派生项的新表。
///
/// 词库已有的短语一律不覆盖：`Light Blue`→「淡蓝色」是官方译名，
/// 不能被派生的「浅蓝色」顶掉。没有可派生项时直接返回原表，不复制。
Map<String, String> _withDerivedColors(Map<String, String> glossary) {
  Map<String, String>? out;
  for (final p in _colorPrefix.entries) {
    for (final c in _colorWords) {
      // `Light Light Blue` 这种组合在游戏里不存在，不必占索引
      if (p.key == 'Light' && c.startsWith('Light ')) continue;
      final term = '${p.key} $c';
      if (glossary.containsKey(term)) continue;
      final cz = _colorNameOverride[c] ?? glossary[c];
      if (cz == null || cz.isEmpty) continue;
      (out ??= <String, String>{...glossary})[term] = '${p.value}$cz';
    }
  }
  return out ?? glossary;
}

/// 最近一份模糊索引的缓存。
///
/// 批量汉化时 20 个 jar 共用同一个词库 Map 实例，若每个 jar 都重建索引，
/// 10 万条词 × ~190ms × 20 = 3.8 秒主线程连续冻结 → Windows 判定「未响应」。
/// 只缓存最近一份即可覆盖批量场景（词库在一次任务里不变）。
/// key 用 identityHashCode + 保留实例引用双重校验，避免哈希碰撞误命中。
_FuzzyIndex? _cachedIndex;
Map<String, String>? _cachedIndexGlossary;
int _cachedIndexMinLen = -1;
String? _cachedIndexTypesKey;

String _typesKey(Set<GlossaryTermType>? types) {
  if (types == null) return '*';
  final names = types.map((e) => e.name).toList()..sort();
  return names.join(',');
}

_FuzzyIndex _fuzzyIndexFor(
  Map<String, String> glossary,
  int minLen,
  Set<GlossaryTermType>? types,
) {
  final tk = _typesKey(types);
  final cached = _cachedIndex;
  if (cached != null &&
      identical(_cachedIndexGlossary, glossary) &&
      _cachedIndexMinLen == minLen &&
      _cachedIndexTypesKey == tk) {
    return cached;
  }
  final built = _FuzzyIndex.build(glossary, minLen, types);
  _cachedIndex = built;
  _cachedIndexGlossary = glossary;
  _cachedIndexMinLen = minLen;
  _cachedIndexTypesKey = tk;
  return built;
}

/// 模糊替换索引：词表哈希直查 + 词尾边界定位，长词优先。
///
/// 旧实现按首字符分桶、桶内逐条比前缀：最大的桶（`S` 开头）有 4.5 万条，
/// 每到一个词首就要把这 4.5 万条扫一遍，实测 555µs/条，30×600 条要 11 秒。
/// 现在改为：先扫一遍文本记下所有「词尾边界」位置，在每个词首处从最长的
/// 边界往回用词表哈希直查（`glossary[子串]`），耗时只和文本长度有关，
/// 与词库有多少条无关。语义保持不变：长词优先 + 词边界 + 先精确后忽略大小写。
class _FuzzyIndex {
  final Map<String, String> glossary;

  /// 忽略大小写回退表：**小写短语 → 译文**（只收多词短语）。
  ///
  /// 为什么需要：原实现按精确大小写匹配，而模组文本里的术语多出现在句中
  /// 小写形态（`... smelting Elemental Echoes in a blast furnace.`），
  /// 词库条目却是 Title Case（`Blast Furnace`）。这些位置一律命中不了，
  /// 英文就原样留在译文里——这正是「带英文原文」词条的一大来源。
  ///
  /// 为什么只放开多词短语：单词若也忽略大小写，`{player.name}` 里的 `name`
  /// 会被替换成「名称」，`pehkui:eye_height` 里的 `height` 会变「高度」，
  /// 直接破坏标识符。短语含空格，不会出现在标识符内部。
  final Map<String, String> ciValue;

  final int minLen;
  final Set<GlossaryTermType>? types;
  final int maxLen;
  final bool _empty;

  const _FuzzyIndex(
    this.glossary,
    this.ciValue,
    this.minLen,
    this.types,
    this.maxLen,
    this._empty,
  );

  bool get isEmpty => _empty;

  static _FuzzyIndex build(
    Map<String, String> glossary,
    int minLen,
    Set<GlossaryTermType>? types,
  ) {
    // 先补上「颜色修饰 + 颜色」的派生词条：
    // 派生项与真实词条同等参与长词优先，所以 `Dark Gray` 会先于
    // `Dark` 命中，逐词拼装就不会发生。词库已有的短语不受影响。
    final g = _withDerivedColors(glossary);
    // 精确匹配直接查 g（哈希表），不需要另建任何桶；这里只建大小写不敏感表。
    final ciValue = <String, String>{};
    var any = false;
    var maxLen = 0;
    g.forEach((t, zh) {
      if (t.length < minLen || zh.isEmpty) return;
      // types == null 时恒参与，词表与旧实现逐字一致
      if (types != null && !types.contains(termTypeOf(t))) return;
      any = true;
      if (t.length > maxLen) maxLen = t.length;
      // 多词短语才进忽略大小写表；全大写短语（如 `MAX HP`）不进，
      // 那种写法本身就带「缩写」语义，忽略大小写容易误伤普通词。
      // 用「是否含小写字母」判断，避免对每个短语做一次 toUpperCase 分配。
      if (!t.contains(' ') || !_hasLowerAscii(t)) return;
      ciValue[t.toLowerCase()] = zh;
    });
    return _FuzzyIndex(g, ciValue, minLen, types, maxLen, !any);
  }

  /// 在位置 [i] 找一个满足词边界、长度 ≥ [minLen] 的最长词条。
  ///
  /// [bounds] 是整段文本里所有词尾边界（升序），从后往前试，先命中的即最长。
  /// 先精确大小写，再回退到多词短语的大小写不敏感匹配（保持旧优先级）。
  (String, String)? _matchAt(String text, int i, List<int> bounds) {
    if (bounds.isEmpty || maxLen <= 0) return null;
    // bounds 升序：用二分定位最后一个不超过 maxLen 的候选词尾。
    // 旧实现从 bounds 末尾（全文末尾）往回扫，长段落（几千字）会退化成 O(n²)，
    // 扫描含研究长文的 JAR 时单条词条就能卡几十秒。
    final maxEnd = i + maxLen;
    var lo = 0;
    var hi = bounds.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (bounds[mid] <= maxEnd) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    final start = lo - 1;
    if (start >= 0) {
      for (var k = start; k >= 0; k--) {
        final j = bounds[k];
        if (j - i < minLen) break;
        final sub = text.substring(i, j);
        final zh = glossary[sub];
        if (zh == null || zh.isEmpty) continue;
        final ts = types;
        if (ts != null && !ts.contains(termTypeOf(sub))) continue;
        return (sub, zh);
      }
      if (ciValue.isNotEmpty) {
        for (var k = start; k >= 0; k--) {
          final j = bounds[k];
          if (j - i < minLen) break;
          final sub = text.substring(i, j);
          final zh = ciValue[sub.toLowerCase()];
          if (zh == null || zh.isEmpty) continue;
          return (sub, zh);
        }
      }
    }
    return null;
  }

  /// 单次扫描完成替换：位置 i 处取满足词边界的最长词条。
  String replace(String text) {
    if (_empty || text.isEmpty) return text;
    final n = text.length;
    // 词尾边界位置：j 处后面不是单词字符（或已到文本末尾），词条才能在这里结束。
    final bounds = <int>[];
    for (var j = minLen; j <= n; j++) {
      if (j == n || !_isWordCu(text.codeUnitAt(j))) bounds.add(j);
    }
    final buf = StringBuffer();
    var i = 0;
    var lastCu = 0; // 已输出内容的最后一个 code unit（左词边界依据）
    while (i < n) {
      final cu = text.codeUnitAt(i);
      String? hit;
      String? zh;
      if (i == 0 || !_isWordCu(lastCu)) {
        final got = _matchAt(text, i, bounds);
        if (got != null) {
          hit = got.$1;
          zh = got.$2;
        }
      }
      // 子短语替换不得引入被替换片段里没有的格式指示符。
      // 词库里存在 key 被截断成句子残片、译文却带 %d 的条目；
      // 一旦拿它做子短语替换，就会把 %d 注入本来没有实参的句子，
      // 游戏内 Formatter 因缺参直接抛异常。这类条目当作未命中处理。
      if (hit != null && zh != null && _introducesFormatSpec(hit, zh)) {
        hit = null;
        zh = null;
      }
      if (hit != null && zh != null) {
        buf.write(zh);
        lastCu = zh.codeUnitAt(zh.length - 1);
        i += hit.length;
        continue;
      }
      buf.writeCharCode(cu);
      lastCu = cu;
      i++;
    }
    return buf.toString().replaceAll(_cjkSpaces, '');
  }
}

/// 是否含 ASCII 小写字母（用来判断短语不是「全大写缩写」）。
bool _hasLowerAscii(String s) {
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    if (c >= 0x61 && c <= 0x7A) return true;
  }
  return false;
}

/// 从一次翻译结果里提取「本次新学到的词条（delta）」。
///
/// 只返回**不在 [glossary] 底子里**、且译文含中文、长度合理的词条，
/// 绝不复制底子本身（内置词库 / 用户已有词条都不会被带进结果）。
/// 底子应为「生效词库」(内置+我的)，用于判断某词是否已经存在。
/// 调用方拿到 delta 后做增量合并（见 AppConfig.mergeBackGlossary），
/// 从而保证「只增不减、不覆盖手改词条、不清空词库」。
Map<String, String> mergeTranslationsIntoGlossary(
  Map<String, String> glossary,
  Map<String, String> flat,
  Map<String, String> translations,
) {
  final out = <String, String>{};
  final cjk = RegExp(r'[\u4e00-\u9fff]');
  flat.forEach((k, en) {
    final zh = translations[k];
    if (zh == null || zh.isEmpty || zh == en) return;
    // 已存在的词条（内置词 / 用户手工维护 / 历史沉淀）一律不收录，
    // 既避免灌入内置词库，也避免覆盖用户手改的译名。
    if (glossary.containsKey(en)) return;
    if (cjk.hasMatch(zh) && zh.length <= 60) {
      out[en] = zh;
    }
  });
  return out;
}
