/// JSON 文本「字符串值」的精确字符区间定位。
///
/// 用途：回写译文时只替换目标值的字面量内容，其余字节（缩进、键顺序、
/// 数字表示如 1e10 / 1.0、注释性空白）全部原样保留，避免
/// jsonDecode + JsonEncoder 重写整个文件造成的格式漂移。
library;

import 'dart:convert';

/// 返回 JSON 文本中所有字符串值的内容区间（不含两侧引号）。
///
/// key 为从根到该值的路径，用 '.' 连接（数组下标为十进制字符串）。
/// 例：`{"a":{"b":"Hi"}}` → `{'a.b': (13, 15)}`。
/// 对象的键本身不记录（只记录值）。解析失败时返回已收集到的部分。
Map<String, (int, int)> jsonStringSpans(String text) =>
    _JsonSpanLocator(text).collect();

/// 把译文编码成「可直接放进 JSON 字符串字面量内部」的形式（不含引号）。
String escapeForJsonValue(String value) {
  final encoded = jsonEncode(value);
  return encoded.substring(1, encoded.length - 1);
}

class _JsonSpanLocator {
  final String s;
  int i = 0;
  final Map<String, (int, int)> out = {};

  _JsonSpanLocator(this.s);

  Map<String, (int, int)> collect() {
    _value(<String>[]);
    return out;
  }

  void _ws() {
    while (i < s.length) {
      final c = s.codeUnitAt(i);
      if (c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d) {
        i++;
      } else {
        break;
      }
    }
  }

  /// 读取一个字符串，返回 (内容 start, 内容 end, 解码后的文本)。
  (int, int, String)? _string() {
    if (i >= s.length || s[i] != '"') return null;
    i++;
    final start = i;
    final buf = StringBuffer();
    while (i < s.length) {
      final c = s[i];
      if (c == '"') {
        final end = i;
        i++;
        return (start, end, buf.toString());
      }
      if (c == '\\') {
        if (i + 1 >= s.length) return null;
        final e = s[i + 1];
        switch (e) {
          case 'n':
            buf.write('\n');
          case 'r':
            buf.write('\r');
          case 't':
            buf.write('\t');
          case 'b':
            buf.write('\b');
          case 'f':
            buf.write('\f');
          case 'u':
            if (i + 5 < s.length) {
              final hex = s.substring(i + 2, i + 6);
              final code = int.tryParse(hex, radix: 16);
              if (code != null) {
                buf.writeCharCode(code);
                i += 6;
                continue;
              }
            }
            buf.write(e);
          default:
            buf.write(e);
        }
        i += 2;
        continue;
      }
      buf.write(c);
      i++;
    }
    return null; // 未闭合
  }

  void _scalar() {
    while (i < s.length) {
      final c = s[i];
      if (c == ',' ||
          c == '}' ||
          c == ']' ||
          c == ' ' ||
          c == '\n' ||
          c == '\r' ||
          c == '\t') {
        break;
      }
      i++;
    }
  }

  void _value(List<String> path) {
    _ws();
    if (i >= s.length) return;
    final c = s[i];
    if (c == '"') {
      final r = _string();
      if (r != null && path.isNotEmpty) {
        out[path.join('.')] = (r.$1, r.$2);
      }
    } else if (c == '{') {
      _object(path);
    } else if (c == '[') {
      _array(path);
    } else {
      _scalar();
    }
  }

  void _object(List<String> path) {
    i++; // {
    while (i < s.length) {
      _ws();
      if (i >= s.length) return;
      if (s[i] == '}') {
        i++;
        return;
      }
      if (s[i] == ',') {
        i++;
        continue;
      }
      final key = _string();
      if (key == null) return;
      _ws();
      if (i >= s.length || s[i] != ':') return;
      i++;
      _value([...path, key.$3]);
      _ws();
      if (i < s.length && s[i] == ',') i++;
    }
  }

  void _array(List<String> path) {
    i++; // [
    var idx = 0;
    while (i < s.length) {
      _ws();
      if (i >= s.length) return;
      if (s[i] == ']') {
        i++;
        return;
      }
      if (s[i] == ',') {
        i++;
        continue;
      }
      _value([...path, '$idx']);
      idx++;
      _ws();
      if (i < s.length && s[i] == ',') i++;
    }
  }
}
