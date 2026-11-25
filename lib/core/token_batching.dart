/// Token-aware 分批：按**估算 token** 而非固定条数切分待译词条，避免长文本
/// 撑爆单次请求（输入超上下文，或输出 JSON 被 max_tokens 截断导致整批回落原文）。
///
/// 设计原则：
/// - **纯 Dart、零依赖**：不引入 tiktoken 等重量级 tokenizer。MC 词条以英文短名
///   和中文译文为主，用「英文 4 字符≈1 token、中日韩/全角 1 字符≈1 token」的
///   保守启发式即可，宁可高估（多切一批）也不要低估导致溢出。
/// - **双约束**：每批同时受 token 预算与条数上限约束，先到者生效。条数上限默认
///   沿用历史值 40，保证普通短词条的行为与旧版完全一致。
/// - **单条超限保护**：一条自身就超过预算时独占一批（不丢弃、不与其它条混合），
///   这样失败只影响这一条，不会连累整批。
/// - 保序、无重复、无遗漏：输入 Map 的遍历顺序即分批顺序。
library;

/// 历史条数上限（与 openai_translate.dart / engines.dart 的旧 batchSize 一致）。
const int kDefaultMaxItemsPerBatch = 40;

/// 单批 token 预算（输入估算 + 输出预留）。
///
/// 取值依据：主流兼容接口上下文普遍 ≥8k；本预算留足 system prompt（含术语
/// 注入最多约 60 条 + 同批 40 条清单）与输出 JSON 的空间。普通 40 条短词条
/// 约数百 token，远低于此值，故不改变既有分批行为；只有长段落才触发细分。
const int kDefaultMaxTokensPerBatch = 6000;

/// 估算一段文本占用的 token 数（保守）。
///
/// - ASCII 英文字母/数字/常见标点：约 4 字符 1 token；
/// - 中日韩表意文字、全角标点、emoji：约 1 字符 1 token（偏高估，安全侧）；
/// - 结果向上取整且至少 1（空串返回 0）。
int estimateTextTokens(String s) {
  if (s.isEmpty) return 0;
  var units = 0.0;
  for (final r in s.runes) {
    if (_isWideToken(r)) {
      units += 1.0;
    } else {
      units += 0.25;
    }
  }
  return units.ceil();
}

bool _isWideToken(int r) {
  // CJK 统一表意文字及扩展、日文假名、韩文、全角字符、CJK 标点、emoji。
  return (r >= 0x2E80 && r <= 0x9FFF) || // CJK radicals + 统一表意文字
      (r >= 0xAC00 && r <= 0xD7AF) || // 韩文音节
      (r >= 0xF900 && r <= 0xFAFF) || // CJK 兼容表意文字
      (r >= 0xFE30 && r <= 0xFE6F) || // CJK 兼容标点
      (r >= 0xFF00 && r <= 0xFF60) || // 全角字符
      (r >= 0xFFE0 && r <= 0xFFE6) || // 全角符号
      (r >= 0x1F300 && r <= 0x1FAFF); // emoji
}

/// 估算单条词条（键 + 源文本）在一次请求中占用的 token。
///
/// 计入：键名、源文本、JSON 结构开销（引号/冒号/逗号/缩进约 8 token），
/// 以及译文输出的预留（按源文本 tokens 再估一份，中文输出通常更短但保守起见
/// 按等量预留）。
int estimateEntryTokens(String key, String value) {
  final src = estimateTextTokens(key) + estimateTextTokens(value);
  const jsonOverhead = 8;
  return src * 2 + jsonOverhead; // 输入 + 输出预留
}

/// 按 token 预算把 [flat] 切成若干批（每批是键列表，顺序与输入一致）。
///
/// [maxTokensPerBatch] 单批 token 预算；[maxItemsPerBatch] 单批条数上限。
/// 两者任一被突破即切新批。空 Map 返回空列表。
List<List<String>> splitTokenBatches(
  Map<String, String> flat, {
  int maxTokensPerBatch = kDefaultMaxTokensPerBatch,
  int maxItemsPerBatch = kDefaultMaxItemsPerBatch,
}) {
  final batches = <List<String>>[];
  if (flat.isEmpty) return batches;

  var current = <String>[];
  var currentTokens = 0;

  for (final entry in flat.entries) {
    final t = estimateEntryTokens(entry.key, entry.value);
    if (current.isNotEmpty &&
        (currentTokens + t > maxTokensPerBatch ||
            current.length >= maxItemsPerBatch)) {
      batches.add(current);
      current = <String>[];
      currentTokens = 0;
    }
    // 单条自身超预算时独占一批：上面已把之前累积的批次切出，这里单独放入，
    // 下一条进来时会因 currentTokens + t > 预算而再次切分，不与他条混合。
    current.add(entry.key);
    currentTokens += t;
  }
  if (current.isNotEmpty) batches.add(current);
  return batches;
}
