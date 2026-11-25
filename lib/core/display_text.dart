/// 「可安全翻译的展示文本」判定规则 + 字段白名单。
///
/// 由 hardcoded_scan.dart 与 deep_scan.dart 共用，避免两套扫描逻辑各写一份
/// 判定规则、改一处漏一处。纯 Dart，可单独测试。
library;

import 'placeholders.dart' show hasCjk;

/// 递归收集时认定为「人类展示文本」的字段。
/// 注意：不含 name（太容易命中 modId / 注册名），display.Name 单独处理。
const Set<String> displayTextSafeKeys = {
  'title',
  'description',
  'subtitle',
  'text',
  'tooltip',
  'message',
  'lore',
  'label',
  'summary',
  'hint',
  'comment',
  'body',
  'header',
  'footer',
};

/// 数组元素视为展示文本的父字段（如 lore: ["第一行", "第二行"]）
const Set<String> displayTextSafeArrayKeys = {
  'lore',
  'tooltip',
  'description',
  'text',
  'lines',
  'pages',
};

/// 脚本中要扫描的方法名（字面量参数）
const List<String> scriptDisplayMethods = [
  'Component.literal',
  'Component.translatable',
  'Component',
  'Text.literal',
  'Text.of',
  'Text',
  'text',
  'tooltip',
  'addTooltip',
  'withName',
  'setCustomName',
  'displayName',
  'name',
  'translate',
  'literal',
];

/// 判断字符串是否像「给玩家看的英文文本」，而不是 ID / 路径 / 数字。
///
/// 采用保守策略：宁可漏掉少数，也不要把 minecraft:stone 之类误翻。
bool looksLikeDisplayText(String raw) {
  final v = raw.trim();
  if (v.isEmpty || v.length > 300) return false;
  if (!RegExp(r'[A-Za-z]').hasMatch(v)) return false;
  if (hasCjk(v)) return false;
  if (v.contains('\\')) return false; // 转义 / 路径 / 正则
  if (v.contains('{') || v.contains('}')) return false; // 文本组件原样
  if (v.startsWith('@') || v.startsWith('/') || v.startsWith('#')) return false;
  // 命名空间 ID：minecraft:stone
  if (RegExp(r'^[a-z0-9_.-]+:[a-z0-9_./-]+$').hasMatch(v)) return false;
  // 纯小写 snake_case 标识符
  if (RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(v)) return false;
  // 数字 / 版本号 / 布尔
  if (RegExp(r'^[0-9]+([.,][0-9]+)*$').hasMatch(v)) return false;
  if (const {'true', 'false', 'null', 'none'}.contains(v.toLowerCase())) {
    return false;
  }
  // 资源路径 / 文件名 / 类名
  if (RegExp(
    r'\.(json|png|jpg|class|toml|txt|js|zs|nbt|snbt|ogg|md)$',
    caseSensitive: false,
  ).hasMatch(v)) {
    return false;
  }
  if (v.contains('://')) return false; // URL
  // 必须像「人话」：含空格，或首字母大写且长度 >= 4
  final hasSpace = v.contains(' ');
  final capitalized = RegExp(r'^[A-Z]').hasMatch(v) && v.length >= 4;
  if (!hasSpace && !capitalized) return false;
  return true;
}
