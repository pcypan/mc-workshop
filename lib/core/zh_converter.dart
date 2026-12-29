/// 繁体 → 简体转换（纯本地、无依赖）。
///
/// 字表取自 OpenCC 的 TSCharacters.txt（Apache-2.0），用 STCharacters.txt
/// 交叉剔除简繁两用字（如「么/乾」），只保留真正的繁体字一对一映射，
/// 范围限常用汉字区 U+4E00–U+9FFF。用于中文检索归一化，不处理词组级转换。
/// 原始来源：https://github.com/BYVoid/OpenCC
library;

part 'zh_converter_table1.dart';
part 'zh_converter_table2.dart';
part 'zh_converter_table3.dart';
part 'zh_converter_table4.dart';
part 'zh_converter_table5.dart';
part 'zh_converter_table6.dart';

/// 繁→简单字映射表（已剔除简繁两用字，不会误伤简体文本）。
const Map<String, String> kTraditionalToSimplified = <String, String>{
  ..._kTraditionalToSimplifiedPart1,
  ..._kTraditionalToSimplifiedPart2,
  ..._kTraditionalToSimplifiedPart3,
  ..._kTraditionalToSimplifiedPart4,
  ..._kTraditionalToSimplifiedPart5,
  ..._kTraditionalToSimplifiedPart6,
};

/// 把文本里的繁体字归一为简体；已是简体的字符原样保留。
String toSimplifiedChinese(String text) {
  if (text.isEmpty) return text;
  final buffer = StringBuffer();
  for (final rune in text.runes) {
    final ch = String.fromCharCode(rune);
    buffer.write(kTraditionalToSimplified[ch] ?? ch);
  }
  return buffer.toString();
}

/// 文本是否包含常见繁体字（用于快速判断是否需要转换）。
bool containsTraditional(String text) {
  for (final rune in text.runes) {
    if (kTraditionalToSimplified.containsKey(String.fromCharCode(rune))) {
      return true;
    }
  }
  return false;
}
