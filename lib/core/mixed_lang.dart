/// 「半翻」检测：中文译文里残留成句的英文片段。
///
/// 背景：模糊子短语替换会把命中的词换成中文、没命中的原样留着，
/// 于是产出 `Only single %s can be used 位于 %s` 这类半成品。
/// 旧三道闸门都只做「含不含中文」的二元判断，半成品必然通关：
///   - glossary.applyGlossaryFuzzy：只要替换结果 != 原文就收下
///   - engines：`_hasCjk(zh)` 为真即算译出
///   - quality：`!_hasCjk` 才报警，半中半英完全静默
///
/// 本模块给出唯一判据，三处共用。判据只认「整段全小写英文散文短语」，
/// 用来把两类东西分开：
///   - 合法残留：模组名 / 专有名词多为 Title Case（`Just Enough Resources`）、
///     注册表 ID（`minecraft:stone`）、缩写（`JEI`）、或孤立单词（`按 ALT`）。
///   - 真半翻：句子没译完，留下 `is not supported` / `for more info` /
///     `in your area` 这类「全小写 + 含虚词」的片段。
///
/// 在 38,137 条真实词库上校准：命中 5 条，5 条全为真错，误报 0。
/// 对比旧判据「出现任意 3 字母英文词即报」会报 1,588 条（信噪比 1:318）。
library;

/// 小写形式的限定词 / 介词 / 助动词。
///
/// 这是区分「散文」与「专有名词」的关键：
///   - 模组名是实词堆叠，几乎不含这类词（`Just Enough Resources`、
///     `Deep Mob Learning`、`Refined Storage`）。
///   - 没译完的句子片段必然带（`is not supported`、`for more info`、
///     `in your area`、`blocks marked in red`）。
///
/// 刻意**排除**的几类词：
///   - `and` / `or` / `but` / `then` / `more` / `most`：常出现在标题与模组名里
///     （`Open Parties and Claims`、`Not Enough Crashes`）。
///   - `of`：同样高频出现在作品名中（`Joy of Painting`、`Edge of Time`），
///     实测它是唯一造成误报的词，摘掉后真实词库误报归零。
const Set<String> _functionWords = {
  'a', 'an', 'the',
  'to', 'in', 'on', 'at', 'by', 'for', 'from',
  'with', 'without', 'into', 'onto', 'over', 'under', 'about',
  'after', 'before', 'around', 'during', 'via', 'per', 'than', 'as', 'if',
  'while', 'when', 'where', 'which', 'that', 'this', 'these', 'those',
  'is', 'are', 'was', 'were', 'be', 'been', 'being', 'am', 'not', 'no',
  'can', 'cannot', 'could', 'will', 'would', 'shall', 'should',
  'may', 'might', 'must', 'do', 'does', 'did', 'has', 'have', 'had',
  'it', 'its', 'you', 'your', 'yours', 'we', 'our', 'they', 'their',
  'he', 'his', 'she', 'her', 'i', 'my', 'me', 'us', 'them',
  'there', 'here', 'up', 'down', 'out', 'off', 'again', 'also',
  'only', 'very', 'some', 'any', 'all', 'each', 'every', 'both',
  'either', 'neither', 'such', 'own', 'same', 'other', 'another',
  'who', 'whom', 'whose', 'why', 'how',
};

/// 连续英文词（至少两个），前后不得紧邻字母，避免把单词内部切开。
final RegExp _asciiWordRun = RegExp(
  r"(?<![A-Za-z])[A-Za-z][A-Za-z'\-]*(?:[ \t]+[A-Za-z][A-Za-z'\-]*)+(?![A-Za-z])",
);

final RegExp _wordSplit = RegExp(r'[ \t]+');

bool _hasCjk(String s) {
  for (final r in s.runes) {
    if (r >= 0x3400 && r <= 0x9fff) return true;
  }
  return false;
}

/// 返回译文里残留的英文散文片段（空列表表示未发现半翻）。
///
/// 仅当**译文含中文**时才检查；纯英文译文属于「未翻译」，由调用方另判。
/// [src] 给出时会要求残留片段确实出现在原文里——凭空冒出的英文不是漏译，
/// 不应归入本类。
List<String> findResidualEnglish(String? src, String? dst) {
  final d = dst ?? '';
  if (d.isEmpty || !_hasCjk(d)) return const [];

  final s = (src ?? '').toLowerCase();
  final found = <String>[];
  for (final m in _asciiWordRun.allMatches(d)) {
    final run = m.group(0)!;
    // 判据核心：片段中必须含有「小写形式的虚词」。
    // 用大小写敏感判断，是因为专有名词的虚词一律首字母大写
    // （`The`、`Your`），而句子中段必为小写。
    final words = run.split(_wordSplit);
    if (!words.any(_functionWords.contains)) continue;
    // 原文里找不到 → 不是「没译完」，而是译文自己造的，不算本类。
    if (s.isNotEmpty && !s.contains(run.toLowerCase())) continue;
    found.add(run);
  }
  return found;
}

/// 便捷判定：译文是否存在半翻。
bool hasResidualEnglish(String? src, String? dst) =>
    findResidualEnglish(src, dst).isNotEmpty;

/// 格式指示符（`%s` / `%1$s` / `{0}` / `{name}`）与颜色码（`§a`）。
/// 它们含英文字母，但不是「没译完的英文」，检查覆盖度前必须先剥掉。
final RegExp _specOrCode = RegExp(
  r'(%[0-9]+\$[sd]?|%[sd]|\{[0-9]+\}|\{[a-zA-Z_][a-zA-Z0-9_.]*\}|\u00a7.)',
);

/// 残余英文词：**两个及以上**连续字母。单字母不算——`x2`（数量）、
/// `3s`（时长）这类写法是游戏里的通用记号，不是漏译。
final RegExp _asciiWord2 = RegExp(r'[A-Za-z]{2,}');

/// 译文是否**未完整覆盖**原文（仍残留英文单词）。
///
/// 这是「模糊子短语替换」能否直接当译文用的唯一判据，与
/// [findResidualEnglish] 分工不同：
///   - 本函数是**覆盖度**判据（还有没有 leftover），零容忍，用于预填闸门；
///   - [findResidualEnglish] 是**性质**判据（leftover 像不像散文），
///     用于引擎输出与质检——那里必须容忍被保留的专有名词。
///
/// 为什么预填必须零容忍：模糊替换只能替换词库里有的词，翻不了没收录的部分。
/// 只要输出里还有英文单词，就说明这句只译了一半，**不能**当译文写盘。
/// 实测（8,541 条真实模组语言文件）：407 条模糊预填里 206 条是半成品
/// （`Manage Waystones` → `Manage 传送石碑`），而旧判据一条都没拦住。
///
/// 纯标点本地化（`,` → `，`）剥完指示符后没有字母，视为完整。
bool isIncompleteTranslation(String? dst) {
  final d = dst ?? '';
  if (d.isEmpty) return true;
  return _asciiWord2.hasMatch(d.replaceAll(_specOrCode, ''));
}

/// 是否存在**相邻重复**的中文片段：`火焰火焰`、`传送传送门`、`冷却时间时间`。
///
/// 成因是拼装：两个相邻词条译成了相同（或同前缀）的中文，接起来就重复了。
/// 典型例子 `Copper Fire Flame`：`Fire` 与 `Flame` 都译作「火焰」，拼出
/// 「铜火焰火焰」。真引擎不会产出这种串，所以它是「拼装」独有的缺陷。
///
/// 只查两字重复：`看看`、`试试` 这类单字叠词是正常中文，
/// `雪白雪白` 这类 ABAB 在游戏文本里几乎不出现——两字重复已足够覆盖实测形态。
bool hasAdjacentRepeatedCjk(String? dst) {
  final d = dst ?? '';
  if (d.length < 4) return false;
  for (var i = 0; i + 4 <= d.length; i++) {
    final a = d.substring(i, i + 2);
    if (a != d.substring(i + 2, i + 4)) continue;
    if (a.runes.every((r) => r >= 0x3400 && r <= 0x9fff)) return true;
  }
  return false;
}

/// 模糊子短语替换的结果能否**直接当译文用**。
///
/// 这里是预填闸门的唯一入口，两条检查都收在此处，避免再次出现
/// 「多个地方各写一套判据、谁都没拦住」的老问题：
///   1. 覆盖度：不得残留英文单词（这条挡住了 206/407 的半成品）；
///   2. 形态：不得出现相邻重复中文（这条挡住拼装产生的 `火焰火焰`）。
bool isPrefillUsable(String? dst) =>
    !isIncompleteTranslation(dst) && !hasAdjacentRepeatedCjk(dst);
