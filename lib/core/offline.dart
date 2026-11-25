/// 离线翻译：导出待翻译 JSON / 导入翻译好的 JSON。
///
/// 移植自 Python 版 `mc_localizer_core.py` 的 export_offline / import_offline。
library;

import 'dart:convert';
import 'dart:io';

/// 导出待翻译 JSON，结构为 {键: {"en": 英文, "zh": 中文}}。
/// [translations] 可选：传入已有译文（mod 自带中文/词库预填结果）会写进 zh 字段。
String exportOffline(
  Map<String, String> flat,
  String outPath, {
  Map<String, String>? translations,
}) {
  final data = <String, Object?>{
    for (final e in flat.entries)
      e.key: {'en': e.value, 'zh': translations?[e.key] ?? ''},
  };
  File(outPath)
      .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
  return outPath;
}

/// 导入翻译好的 JSON，返回 {键: 中文}。
/// 兼容两种格式：{键: {"en","zh"}} 或 {键: 中文}；空 zh 自动回退为原文。
Map<String, String> importOffline(String inPath) {
  String raw;
  try {
    raw = File(inPath).readAsStringSync(); // File.readAsString 自动去 BOM
  } on FileSystemException {
    throw Exception('无法读取文件：$inPath');
  }
  Object? data;
  try {
    data = jsonDecode(raw);
  } on FormatException catch (e) {
    throw Exception('JSON 格式错误：${e.message}');
  }
  if (data is! Map) {
    throw Exception('JSON 顶层应为对象');
  }
  final translations = <String, String>{};
  data.forEach((k, v) {
    if (v is Map) {
      final zh = (v['zh'] ?? '').toString().trim();
      final en = (v['en'] ?? '').toString();
      translations['$k'] = zh.isNotEmpty ? zh : en;
    } else {
      final s = '$v'.trim();
      translations['$k'] = s.isNotEmpty ? s : '';
    }
  });
  return translations;
}
