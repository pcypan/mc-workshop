/// 语言文件解析与序列化：jar 内的 en_us.json / en_us.lang → 扁平 {键:值}。
///
/// 移植自 Python 版 `mc_localizer_core.py` 的 flatten_json / unflatten_json /
/// decode_lang_bytes / parse_lang_bytes / serialize_lang_zh。
library;

import 'dart:convert';

/// 递归展平嵌套 JSON 为扁平 {点分键: 字符串值} 字典
Map<String, String> flattenJson(Object? obj, [String prefix = '']) {
  final flat = <String, String>{};
  if (obj is Map) {
    obj.forEach((k, v) {
      final nk = prefix.isEmpty ? '$k' : '$prefix.$k';
      if (v is Map) {
        flat.addAll(flattenJson(v, nk));
      } else if (v is String) {
        flat[nk] = v;
      } else {
        flat[nk] = '$v'; // 数字/布尔等也原样转字符串保留
      }
    });
  }
  return flat;
}

/// 把扁平 {点分键: 值} 还原成嵌套 Map（与 flattenJson 互逆）
Map<String, Object?> unflattenJson(Map<String, String> flat) {
  final root = <String, Object?>{};
  flat.forEach((key, val) {
    final parts = key.split('.');
    var d = root;
    for (var i = 0; i < parts.length - 1; i++) {
      final p = parts[i];
      final nxt = d[p];
      if (nxt is Map<String, Object?>) {
        d = nxt;
      } else {
        final m = <String, Object?>{};
        d[p] = m;
        d = m;
      }
    }
    d[parts.last] = val;
  });
  return root;
}

/// 语言文件元信息
class LangMeta {
  final String type; // 'json' | 'lang'
  final bool nested; // json 是否嵌套结构
  final List<String> order; // lang 的键顺序
  final String encoding; // 实际解码编码
  final bool bom; // 源文件是否带 UTF-8 BOM（决定产物是否带 BOM）
  LangMeta({
    required this.type,
    this.nested = false,
    this.order = const [],
    this.encoding = 'utf-8',
    this.bom = false,
  });
}

/// 解析结果：扁平字典 + 元信息
class ParsedLang {
  final Map<String, String> flat;
  final LangMeta meta;
  ParsedLang(this.flat, this.meta);
}

/// 解码语言文件字节（UTF-8→GBK→Latin-1 回退），返回 (text, encoding)
(String, String) decodeLangBytes(List<int> data) {
  // 尝试 utf-8（含 BOM）
  for (final enc in ['utf-8', 'gbk', 'latin-1']) {
    try {
      final text = _decodeWith(data, enc);
      return (text, enc);
    } on FormatException {
      continue;
    }
  }
  // 兜底：replace 模式
  return (utf8.decode(data, allowMalformed: true), 'utf-8');
}

String _decodeWith(List<int> data, String enc) {
  switch (enc) {
    case 'utf-8':
      // 去掉 UTF-8 BOM
      var bytes = data;
      if (bytes.length >= 3 &&
          bytes[0] == 0xEF &&
          bytes[1] == 0xBB &&
          bytes[2] == 0xBF) {
        bytes = bytes.sublist(3);
      }
      return utf8.decode(bytes);
    case 'gbk':
      return _gbkDecode(data);
    case 'latin-1':
      return String.fromCharCodes(data);
    default:
      return utf8.decode(data);
  }
}

// GBK 解码：dart:convert 无内置 GBK codec。
// 用近似策略：纯 ASCII 字节正常映射，双字节区用 U+FFFD 占位，
// 保证老 .lang 文件能读出来（不崩）——与原版「GBK 回退」目标一致。
String _gbkDecode(List<int> data) {
  final sb = StringBuffer();
  var i = 0;
  while (i < data.length) {
    final b = data[i];
    if (b < 0x80) {
      sb.writeCharCode(b);
      i++;
    } else if (i + 1 < data.length) {
      sb.writeCharCode(0xFFFD);
      i += 2;
    } else {
      sb.writeCharCode(0xFFFD);
      i++;
    }
  }
  return sb.toString();
}

/// 解析语言文件字节
  ParsedLang parseLangBytes(List<int> data, bool isJson) {
  final hasBom = data.length >= 3 &&
      data[0] == 0xEF &&
      data[1] == 0xBB &&
      data[2] == 0xBF;
  final (text, enc) = decodeLangBytes(data);
  if (isJson) {
    dynamic obj;
    try {
      obj = jsonDecode(text);
    } on FormatException {
      // 模组作者手写的 lang JSON 常带 `//` 注释（甚至整行注释）与尾随逗号。
      // Minecraft 侧的 Gson 容忍这些，严格 jsonDecode 不容忍 —— 结果是整个 jar
      // 被判「语言文件解析失败」直接跳过（真实样本：dimdungeons）。
      // 这里做一次宽容解析：只有严格解析失败才走，且只删注释/尾随逗号，
      // 不碰字符串内容（`http://…` 里的 `//` 必须原样保留）。
      final lenient = _stripJsonComments(text);
      obj = jsonDecode(lenient);
    }
    final flat = flattenJson(obj);
    final nested = obj is Map && obj.values.any((v) => v is Map);
    return ParsedLang(
      flat,
      LangMeta(type: 'json', nested: nested, encoding: enc, bom: hasBom),
    );
  } else {
    final flat = <String, String>{};
    final order = <String>[];
    for (final line in text.split('\n')) {
      final stripped = line.trim();
      if (stripped.isEmpty || stripped.startsWith('#')) continue;
      if (!line.contains('=')) continue;
      final idx = line.indexOf('=');
      final key = line.substring(0, idx).trim();
      final val = line.substring(idx + 1).trim();
      if (key.isNotEmpty) {
        flat[key] = val;
        order.add(key);
      }
    }
    return ParsedLang(
      flat,
      LangMeta(type: 'lang', order: order, encoding: enc, bom: hasBom),
    );
  }
}

/// 宽容化处理 JSON 文本：删掉字符串外的 `//` `/* */` 注释与多余尾随逗号。
///
/// 只用于「严格解析已经失败」的兜底路径，保证不会把合法 JSON 改坏。
/// 逐字符扫描而不是正则，是因为必须区分「字符串内的 //」与「注释」：
/// `"url": "https://example.com"` 一定不能被削掉半截。
String stripJsonCommentsForTest(String text) => _stripJsonComments(text);

String _stripJsonComments(String text) {
  final out = StringBuffer();
  var inString = false;
  var escaped = false;
  var i = 0;
  while (i < text.length) {
    final ch = text[i];
    if (inString) {
      out.write(ch);
      if (escaped) {
        escaped = false;
      } else if (ch == r'\') {
        escaped = true;
      } else if (ch == '"') {
        inString = false;
      }
      i++;
      continue;
    }
    if (ch == '"') {
      inString = true;
      out.write(ch);
      i++;
      continue;
    }
    // 行注释：吃到行尾（换行保留，行号不会漂移）
    if (ch == '/' && i + 1 < text.length && text[i + 1] == '/') {
      while (i < text.length && text[i] != '\n') {
        i++;
      }
      continue;
    }
    // 块注释：吃到 */（换行保留）
    if (ch == '/' && i + 1 < text.length && text[i + 1] == '*') {
      i += 2;
      while (i + 1 < text.length &&
          !(text[i] == '*' && text[i + 1] == '/')) {
        if (text[i] == '\n') out.write('\n');
        i++;
      }
      i += 2;
      continue;
    }
    out.write(ch);
    i++;
  }
  // 尾随逗号：`, }` / `, ]`（此时注释已清掉，可以安全按正则处理）
  return out.toString().replaceAllMapped(
        RegExp(r',(\s*[}\]])'),
        (m) => m.group(1)!,
      );
}

/// 把翻译结果序列化为中文语言文件字节
/// - json: 还原嵌套结构（若原本嵌套）
/// - lang: 按原键顺序输出 key=中文
/// - BOM：**只在源文件带 BOM 时输出**（修复 .lang 首键 \ufeff 污染）
/// - [extra]：jar 自带 zh_cn 里有、但 en_us 里没有的额外键（官方中文）。
///   zh_cn 文件是整文件覆盖，若不带上这些键，装汉化包后它们会掉回英文。
List<int> serializeLangZh(
  Map<String, String> flat,
  LangMeta meta,
  Map<String, String> translations, {
  Map<String, String> extra = const {},
}) {
  // 只保留 en 键集之外的额外键；已在 flat 里的键以译文/底子为准。
  final extraOnly = <String, String>{
    for (final e in extra.entries)
      if (!flat.containsKey(e.key)) e.key: e.value,
  };

  bool shouldEmitTranslation(String? value, String source) {
    if (value == null) return false;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return false;
    // 翻译失败/未翻译时调用方可能用英文原文回填。不能把这种值写进最高优先级
    // 资源包：否则它会显式覆盖整合包、I18n 或 Mod 内置的同键中文。省略后
    // Minecraft 仍会按资源包层级与 en_us 回退，没有更低优先级中文时表现不变。
    if (trimmed == source.trim()) return false;
    return true;
  }
  // BOM 只在源文件本身带 BOM 时写（豆包 B1）：
  // 旧版无条件写 BOM，会把 .lang 产物第一个键粘成 \ufeffxxx，游戏按英文键
  // 匹配不到、这一条永远回落英文。JSON 多数现代 mod 源不带 BOM，也一并修正。
  final utf8Body = switch (meta.type) {
    'json' => () {
      final zhFlat = <String, String>{
        for (final k in flat.keys)
          if (shouldEmitTranslation(translations[k], flat[k] ?? ''))
            k: translations[k]!,
        ...extraOnly,
      };
      final obj = meta.nested ? unflattenJson(zhFlat) : zhFlat;
      return const JsonEncoder.withIndent('  ').convert(obj);
    }(),
    _ => () {
      final order = meta.order.isNotEmpty ? meta.order : flat.keys.toList();
      final lines = <String>[];
      for (final key in order) {
        final raw = translations[key];
        if (!shouldEmitTranslation(raw, flat[key] ?? '')) continue;
        // 安全：.lang 一行一条 key=value，行结构就是文件结构。
        // 译文来自翻译引擎（不可信），若含换行/控制字符就会「长出」新条目，
        // 绕过 batch 键集约束。这里把行分隔符与控制字符压成空格，
        // 与 JSON 分支的 JsonEncoder 转义保持等价的强度。
        final val = raw!.replaceAll(RegExp(r'[\r\n\u0000-\u0008\u000b\u000c\u000e-\u001f]'), ' ');
        lines.add('$key=$val');
      }
      for (final e in extraOnly.entries) {
        final val = e.value.replaceAll(RegExp(r'[\r\n\u0000-\u0008\u000b\u000c\u000e-\u001f]'), ' ');
        lines.add('${e.key}=$val');
      }
      final body = '${lines.join('\n')}\n';
      // 结构自检：输出换行数必须恰好等于实际输出键数（每个键一行，末尾额外一个换行）。
      // 一旦将来有人放松上面的归一化，这里会立刻暴露。
      assert(
        '\n'.allMatches(body).length == lines.length,
        '.lang 序列化行数与输出键数不一致（可能存在换行注入）',
      );
      return body;
    }(),
  };
  if (meta.bom) {
    return [...const [0xEF, 0xBB, 0xBF], ...utf8.encode(utf8Body)];
  }
  return utf8.encode(utf8Body);
}
