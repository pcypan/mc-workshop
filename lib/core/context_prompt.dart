/// 上下文提示词增强（借鉴 AiNiee 思维链 + Crowdin 语境）。
///
/// 原有 system prompt 是固定文本，模型不知道同批还有哪些词条、术语表怎么规定。
/// 本模块把「相关术语表 + 同批词条清单」注入提示词，让模型在翻译时互相参照，
/// 显著提升同一 Mod 内术语一致性（如 Item A / Item B 都含 "Ingot" 时统一译「锭」）。
///
/// 纯 Dart，可单测；不改变调用结构，只在拼 messages 时多拼一段 system content。
library;

/// 构造增强后的 system prompt。
///
/// [basePrompt] 原有固定提示词；[glossary] 生效词库；[batchKeys] 本批英文原文；
/// [maxTerms] 最多注入多少术语（防提示词过长烧 token），[maxKeys] 同批词条上限。
String buildContextPrompt(
  String basePrompt, {
  Map<String, String> glossary = const {},
  Iterable<String> batchKeys = const [],
  int maxTerms = 60,
  int maxKeys = 40,
}) {
  final buf = StringBuffer(basePrompt.trim());

  // ① 术语表：优先注入与当前批次词条有交集的术语，避免整库塞满。
  final keys = batchKeys.where((k) => k.trim().isNotEmpty).toList();
  final keyText = keys.join(' ').toLowerCase();
  final relevant = <MapEntry<String, String>>[];
  final rest = <MapEntry<String, String>>[];
  for (final e in glossary.entries) {
    if (e.value.trim().isEmpty) continue;
    final en = e.key.trim().toLowerCase();
    if (en.isEmpty) continue;
    if (_containsToken(keyText, en)) {
      relevant.add(e);
    } else {
      rest.add(e);
    }
  }
  // 相关的排前，其余按词库原序补足，控制总量。
  final chosen = <MapEntry<String, String>>[
    ...relevant.take(maxTerms),
    ...rest.take(maxTerms > relevant.length ? maxTerms - relevant.length : 0),
  ];
  if (chosen.isNotEmpty) {
    buf.writeln();
    buf.writeln('【术语表 · 必须严格遵循以下固定译法，不要自行发挥】');
    for (final e in chosen) {
      buf.writeln('${e.key} = ${e.value}');
    }
  }

  // ② 同批词条：给模型一个全局视图，保持前后一致。
  if (keys.isNotEmpty) {
    final shown = keys.length > maxKeys ? keys.sublist(0, maxKeys) : keys;
    buf.writeln();
    buf.writeln('【本批词条 · 翻译时请互相参照，同一专有名词前后必须一致】');
    for (final k in shown) {
      buf.writeln('- $k');
    }
    if (keys.length > maxKeys) {
      buf.writeln('… 其余 ${keys.length - maxKeys} 条省略');
    }
  }

  return buf.toString();
}

/// 判断 [haystack]（已小写）是否包含 [needle] 作为完整词或子串（≥3 字符）。
/// 短词（如 "On"）不做子串匹配，避免命中 "Stone" 里的 "on"。
bool _containsToken(String haystack, String needle) {
  final n = needle.trim();
  if (n.isEmpty) return false;
  if (n.length < 3) {
    return RegExp(r'\b' + RegExp.escape(n) + r'\b').hasMatch(haystack);
  }
  return haystack.contains(n);
}
