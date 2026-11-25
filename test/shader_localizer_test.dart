// 光影包汉化核心回归：只认 shaders/lang/en_us.lang，不碰 GLSL 源码；
// 已有 zh_CN 预填、产物 zip 保留原条目并写入 zh_CN.lang。
import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:test/test.dart';

import 'package:mc_localizer_flutter/core/shader_localizer.dart';

List<int> _zip(Map<String, String> files) {
  final a = Archive();
  files.forEach((name, content) {
    final bytes = utf8.encode(content);
    a.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return ZipEncoder().encode(a) ?? <int>[];
}

Map<String, String> _unzip(List<int> bytes) {
  final a = ZipDecoder().decodeBytes(bytes);
  return {
    for (final f in a.files.where((f) => f.isFile))
      f.name: utf8.decode(f.content as List<int>),
  };
}

void main() {
  const enLang = 'shaders/lang/en_US.lang';
  const zhLang = 'shaders/lang/zh_CN.lang';
  const glsl = '''
#version 120
#define SHADOW_RESOLUTION 2048 //[1024 2048 4096]
uniform sampler2D gbuffer;
void main() {
  gl_FragColor = texture2D(gbuffer, gl_TexCoord[0].st);
}
''';

  test('识别 en_US.lang，忽略 GLSL 代码宏与选项值', () {
    final zip = _zip({
      enLang: '#comment\nprofile.LOW=Performance: §aLow\noption.shadow=Shadow Quality\n',
      'shaders/final.fsh': glsl,
      'shaders/lib/util.glsl': glsl,
    });
    final scan = scanShaderLangFromZip(zip);
    expect(scan, isNotNull);
    expect(scan!.parsed.flat.keys, containsAll(['profile.LOW', 'option.shadow']));
    expect(scan.parsed.flat.length, 2);
    expect(scan.remaining.length, 2);
    expect(scan.existingZh, isNull);
  });

  test('无 en_us 语言文件的光影包返回 null（不翻译 GLSL）', () {
    final zip = _zip({'shaders/final.fsh': glsl});
    expect(scanShaderLangFromZip(zip), isNull);
  });

  test('已有 zh_CN 作为预填，remaining 只含缺失项', () {
    final zip = _zip({
      enLang: 'option.a=Alpha\noption.b=Beta\n',
      zhLang: 'option.a=阿尔法\n',
      'shaders/final.fsh': glsl,
    });
    final scan = scanShaderLangFromZip(zip)!;
    expect(scan.prefilled['option.a'], '阿尔法');
    expect(scan.remaining.keys, ['option.b']);
  });

  test('产物 zip 保留原 GLSL 字节不变，新增 zh_CN.lang', () {
    final zip = _zip({
      enLang: 'option.a=Alpha\noption.b=Beta\n',
      'shaders/final.fsh': glsl,
    });
    final scan = scanShaderLangFromZip(zip)!;
    final out = buildLocalizedShaderZip(zip, scan, {
      'option.a': '阿尔法',
      'option.b': '贝塔',
    });
    final files = _unzip(out);
    expect(files[zhLang], contains('option.a=阿尔法'));
    expect(files[zhLang], contains('option.b=贝塔'));
    expect(files['shaders/final.fsh'], glsl, reason: 'GLSL 必须逐字节保留');
  });

  test('已有 zh_CN 时替换而不是堆两份', () {
    final zip = _zip({
      enLang: 'option.a=Alpha\noption.b=Beta\n',
      zhLang: 'option.a=旧译\n',
    });
    final scan = scanShaderLangFromZip(zip)!;
    final out = buildLocalizedShaderZip(zip, scan, {
      'option.a': '新译',
      'option.b': '贝塔',
    });
    final files = _unzip(out);
    expect(files[zhLang], contains('option.a=新译'));
    expect(files[zhLang], isNot(contains('旧译')));
    // 旧的中文文件条目不应重复出现
    final count = ZipDecoder()
        .decodeBytes(out)
        .files
        .where((f) => f.name.replaceAll('\\', '/') == zhLang)
        .length;
    expect(count, 1);
  });
}
