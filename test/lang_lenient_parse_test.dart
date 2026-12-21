// 语言文件宽容解析：手写 JSON 带注释 / 尾随逗号时必须还能读
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/lang_parser.dart';

void main() {
  test('行注释不会让整个语言文件解析失败', () {
    const src = '''{
    "itemGroup.dimdungeons": "Dimensional Dungeons",
    "dimdungeons:activate_key": "Key Activation", // JEI
    // these trophy strings are not used
    "dimdungeons:trophy": "Trophy"
}''';
    final p = parseLangBytes(utf8.encode(src), true);
    expect(p.flat['dimdungeons:activate_key'], 'Key Activation');
    expect(p.flat['dimdungeons:trophy'], 'Trophy');
    expect(p.flat.length, 3);
  });

  test('块注释与尾随逗号也能容忍', () {
    const src = '''{
    /* 手写块注释
       跨两行 */
    "a": "A",
    "b": "B",
}''';
    final p = parseLangBytes(utf8.encode(src), true);
    expect(p.flat, {'a': 'A', 'b': 'B'});
  });

  test('字符串里的 // 和 /* 必须原样保留', () {
    const src = '''{
    "url": "https://example.com/a//b",
    "glob": "assets/*.png",
    "note": "say \\"hi\\" // not a comment"
}''';
    final p = parseLangBytes(utf8.encode(src), true);
    expect(p.flat['url'], 'https://example.com/a//b');
    expect(p.flat['glob'], 'assets/*.png');
    expect(p.flat['note'], 'say "hi" // not a comment');
  });

  test('合法 JSON 不会因为宽容通道被改写', () {
    const src = '{"a": "1, 2", "b": {"c": "3"}}';
    final p = parseLangBytes(utf8.encode(src), true);
    expect(p.flat, {'a': '1, 2', 'b.c': '3'});
    expect(p.meta.nested, isTrue);
  });

  test('真正损坏的 JSON 仍然报错，不静默吞掉', () {
    expect(
      () => parseLangBytes(utf8.encode('{"a": "b"'), true),
      throwsA(isA<FormatException>()),
    );
  });

  test('剥离函数单独可用（供上层复用的公共入口保持稳定）', () {
    expect(stripJsonCommentsForTest('{"a":1 /*x*/,}'), '{"a":1 }');
  });
}
