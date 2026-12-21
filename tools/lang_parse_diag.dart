// 诊断：dimdungeons 的语言文件为什么解析失败。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart' show findLangFiles, readEntry, getLangCode;
import 'package:mc_localizer_flutter/core/lang_parser.dart';

void main() {
  const jar = r'D:\MCWorkshop\ProbeInstall\mods\dimdungeons-194-forge-1.20.1.jar';
  final langs = findLangFiles(jar);
  stdout.writeln('语言文件 ${langs.length} 个:');
  for (final l in langs) {
    stdout.writeln('  · $l  (code=${getLangCode(l)})');
  }
  final archive = ZipDecoder().decodeBytes(File(jar).readAsBytesSync());
  for (final l in langs) {
    final bytes = readEntry(jar, l);
    stdout.writeln('\n--- $l (${bytes.length} 字节) ---');
    final head = utf8.decode(bytes.take(120).toList(), allowMalformed: true);
    stdout.writeln('  头部: ${head.replaceAll('\n', r'\n')}');
    final isJson = l.endsWith('.json');
    try {
      final p = parseLangBytes(bytes, isJson);
      stdout.writeln('  OK: ${p.flat.length} 条');
    } catch (e) {
      stdout.writeln('  FAIL: $e');
      // 找第一个不是合法 UTF-8 或 JSON 的位置
      if (isJson) {
        try {
          jsonDecode(utf8.decode(bytes, allowMalformed: true));
        } catch (e2) {
          stdout.writeln('  jsonDecode: $e2');
        }
      }
      // 扫 BOM / 非法字节
      for (var i = 0; i < bytes.length; i++) {
        if (bytes[i] > 127) {
          final slice = bytes.sublist(i, (i + 8).clamp(0, bytes.length));
          stdout.writeln('  首个非 ASCII 字节 @${i}: $slice');
          break;
        }
      }
    }
  }
  // 顺带看有没有非标准格式的 lang
  for (final f in archive) {
    if (!f.isFile) continue;
    if (!f.name.contains('/lang/')) continue;
    stdout.writeln('  [jar] ${f.name}');
  }
}
