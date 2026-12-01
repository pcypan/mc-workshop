// 一次性工具：把编译期 const 词库导出为紧凑 JSON asset。
// 用法：flutter test tools/export_cfpa_json.dart
// 导出后即可把 cfpa_builtin_glossary.dart 瘦身为运行时加载封装。
library;

import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/cfpa_builtin_glossary.dart';
import 'package:test/test.dart';

void main() {
  test('导出 CFPA 词库 JSON', () {
    final out = File('assets/cfpa_builtin_glossary.json');
    out.writeAsStringSync(jsonEncode(cfpaBuiltinGlossary));
    // ignore: avoid_print
    print('导出 ${cfpaBuiltinGlossary.length} 条 -> ${out.path} (${out.lengthSync()} bytes)');
    expect(cfpaBuiltinGlossary.length, greaterThan(90000));
  });
}
