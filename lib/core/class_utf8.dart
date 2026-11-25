/// Java .class 常量池的只读解析：提取所有 CONSTANT_Utf8 字符串。
///
/// 用途：检测「写死在 Java 代码里」的英文显示文本（GUI 标题、提示语等），
/// 这类文本不在任何语言文件、也不在资源 JSON 里，是「装了汉化仍有英文」
/// 的常见元凶。**只做检测报告，不自动改写字节码**——常量池里混有类名、
/// 方法名、描述符、日志文本和逻辑 key，自动替换风险过高。
library;

import 'dart:convert';

/// 解析 [bytes]，返回常量池中所有 Utf8 常量（按出现顺序，可能重复）。
/// 非 class 文件、截断或遇到未知 tag 时，返回已解析到的部分而不抛异常。
List<String> classUtf8Constants(List<int> bytes) {
  final out = <String>[];
  if (bytes.length < 10) return out;
  int u2(int o) => (bytes[o] << 8) | bytes[o + 1];
  if (u2(0) != 0xCAFE || u2(2) != 0xBABE) return out;

  final count = u2(8);
  if (count < 1) return out;
  var p = 10; // constant_pool 起始
  var idx = 1;
  while (idx < count && p < bytes.length) {
    final tag = bytes[p++];
    switch (tag) {
      case 1: // CONSTANT_Utf8: u2 length + bytes
        if (p + 2 > bytes.length) return out;
        final len = u2(p);
        p += 2;
        if (p + len > bytes.length) return out;
        out.add(utf8.decode(bytes.sublist(p, p + len), allowMalformed: true));
        p += len;
      case 3: // Integer
      case 4: // Float
        p += 4;
      case 5: // Long（占两个池位）
      case 6: // Double（占两个池位）
        p += 8;
        idx++;
      case 7: // Class
      case 8: // String
      case 16: // MethodType
      case 19: // Module
      case 20: // Package
        p += 2;
      case 9: // Fieldref
      case 10: // Methodref
      case 11: // InterfaceMethodref
      case 12: // NameAndType
      case 17: // Dynamic
      case 18: // InvokeDynamic
        p += 4;
      case 15: // MethodHandle: u1 reference_kind + u2 reference_index
        p += 3;
      default:
        return out; // 未知 tag：安全中止
    }
    idx++;
  }
  return out;
}

/// 常量池里高频出现的 JVM 属性名 / 内部名，不是给玩家看的文本。
const Set<String> _jvmInternalNames = {
  'Code',
  'SourceFile',
  'LineNumberTable',
  'LocalVariableTable',
  'LocalVariableTypeTable',
  'StackMapTable',
  'Exceptions',
  'ConstantValue',
  'BootstrapMethods',
  'InnerClasses',
  'NestMembers',
  'NestHost',
  'Record',
  'Signature',
  'Deprecated',
  'RuntimeVisibleAnnotations',
  'RuntimeInvisibleAnnotations',
  'AnnotationDefault',
  'EnclosingMethod',
  'Synthetic',
};

/// 不带空格、但确实是 GUI 常见按钮/标签的单词。
/// 常量池里的单个驼峰词绝大多数是类名或属性名，因此只放行这份白名单。
const Set<String> _shortGuiWords = {
  'Cancel',
  'Close',
  'Save',
  'Load',
  'Open',
  'Back',
  'Next',
  'Done',
  'Start',
  'Stop',
  'Apply',
  'Reset',
  'Reload',
  'Enable',
  'Disable',
  'Settings',
  'Options',
  'Confirm',
  'Search',
  'Refresh',
  'Delete',
};

/// 判断一个 Utf8 常量是否「疑似给玩家看的英文文本」。
///
/// 在通用判定之外额外排除 Java 世界的高频噪声：类名/包名、JVM 描述符、
/// 格式串、全大写常量、日志文案、注解/属性名等。宁缺毋滥——这里只做
/// 检测报告，误报会让用户以为能自动汉化。
bool looksLikeClassDisplayText(String raw, bool Function(String) base) {
  final v = raw.trim();
  if (!base(v)) return false;
  if (_jvmInternalNames.contains(v)) return false;
  if (v.contains('/') ||
      v.contains(';') ||
      v.contains('(') ||
      v.contains(')') ||
      v.contains('[') ||
      v.contains(']')) {
    return false;
  }
  if (v.contains('%') || v.contains('{}') || v.contains('\${')) return false;
  if (v.startsWith('java') ||
      v.startsWith('javax') ||
      v.startsWith('net.minecraft') ||
      v.startsWith('com.') ||
      v.startsWith('org.')) {
    return false;
  }
  // 全大写常量名（LOG_TAG / MAX_COUNT）不算展示文本
  if (v == v.toUpperCase() && !v.contains(' ')) return false;
  // 常见日志/内部字段名
  if (RegExp(
    r'^(logger|modid|version|config|field_\d+|f_\d+)$',
    caseSensitive: false,
  ).hasMatch(v)) {
    return false;
  }
  // 单个驼峰词基本都是类名/属性名，只放行 GUI 常见词
  if (!v.contains(' ') && !_shortGuiWords.contains(v)) return false;
  return true;
}
