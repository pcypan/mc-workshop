/// CFPA 资源包词库提取测试：配对逻辑、过滤规则、坏包容错。
library;

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/cfpa_glossary.dart';
import 'package:test/test.dart';

void main() {
  List<int> makeZip(Map<String, String> files) {
    final a = Archive();
    files.forEach((k, v) {
      a.addFile(ArchiveFile.bytes(k, utf8.encode(v)));
    });
    return ZipEncoder().encode(a);
  }

  test('从 en_us + zh_cn 配对生成词库', () {
    final bytes = makeZip({
      'assets/minecraft/lang/en_us.json': jsonEncode({
        'block.minecraft.stone': 'Stone',
        'item.minecraft.diamond': 'Diamond',
      }),
      'assets/minecraft/lang/zh_cn.json': jsonEncode({
        'block.minecraft.stone': '石头',
        'item.minecraft.diamond': '钻石',
      }),
    });
    final r = parseCfpaZip(bytes);
    expect(r.ok, isTrue, reason: r.error);
    expect(r.terms, 2);
    expect(r.namespaces, 1);
    expect(r.entries['Stone'], '石头');
    expect(r.entries['Diamond'], '钻石');
  });

  test('过滤占位符/格式符/无中文的条目', () {
    final bytes = makeZip({
      'assets/mod/lang/en_us.json': jsonEncode({
        'a': 'Hello %s',
        'b': 'Red',
        'c': 'Plain text',
        'd': '§cColored',
        'e': 'Good',
      }),
      'assets/mod/lang/zh_cn.json': jsonEncode({
        'a': '你好 %s',
        'b': 'Red', // 与原文相同，跳过
        'c': '普通文本',
        'd': '§c着色的',
        'e': 'English only', // 无中文，跳过
      }),
    });
    final r = parseCfpaZip(bytes);
    expect(r.ok, isTrue);
    expect(r.entries['Hello'], '你好'); // %s 被清理
    expect(r.entries['Colored'], '着色的'); // §c 被清理
    expect(r.entries['Plain text'], '普通文本');
    expect(r.entries.containsKey('Red'), isFalse);
    expect(r.entries.containsKey('English only'), isFalse);
    expect(r.skipped, 2);
  });

  test('多个命名空间全部配对，缺一边的不算', () {
    final bytes = makeZip({
      'assets/a/lang/en_us.json': jsonEncode({'k': 'Apple'}),
      'assets/a/lang/zh_cn.json': jsonEncode({'k': '苹果'}),
      'assets/b/lang/en_us.json': jsonEncode({'k': 'Berry'}),
      'assets/b/lang/zh_cn.json': jsonEncode({'k': '浆果'}),
      'assets/c/lang/en_us.json': jsonEncode({'k': 'Cherry'}),
    });
    final r = parseCfpaZip(bytes);
    expect(r.terms, 2);
    expect(r.namespaces, 2);
    expect(r.entries.containsKey('Cherry'), isFalse);
  });

  test('坏包/空包不抛异常，返回失败', () {
    expect(parseCfpaZip([1, 2, 3]).ok, isFalse);
    expect(parseCfpaZip(makeZip({'readme.txt': 'nothing'})).ok, isFalse);
  });

  test('非 lang 路径与非法 JSON 被忽略', () {
    final bytes = makeZip({
      'assets/mod/textures/x.png': 'binary',
      'assets/mod/lang/en_us.json': '{bad json',
      'assets/mod/lang/zh_cn.json': '{"k":"中文"}',
      'pack.mcmeta': jsonEncode({'pack': {}}),
    });
    final r = parseCfpaZip(bytes);
    expect(r.ok, isFalse);
    expect(r.terms, 0);
  });
}
