// 硬编码检测 v2 测试：JSON span 保真回写、SNBT、class 常量池报告、
// Isolate 可运行性、以及复用压缩字节后二进制条目不受影响。
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/class_utf8.dart';
import 'package:mc_localizer_flutter/core/deep_scan.dart'
    show DeepScanOptions, deepScanJar;
import 'package:mc_localizer_flutter/core/hardcoded_scan.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart' show readEntry;
import 'package:mc_localizer_flutter/core/json_spans.dart';
import 'package:test/test.dart';

void _makeJar(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  File(path).writeAsBytesSync(ZipEncoder().encode(archive)!);
}

List<int> _b(String s) => utf8.encode(s);

/// 构造最小 .class 常量池（不放 Long/Double 双槽常量）
List<int> _u2(int v) => [(v >> 8) & 0xff, v & 0xff];

List<int> _utf8Const(String s) {
  final bytes = _b(s);
  return [1, ..._u2(bytes.length), ...bytes];
}

List<int> _makeClass(List<List<int>> pool) => [
  0xCA, 0xFE, 0xBA, 0xBE, // magic
  ..._u2(0), // minor
  ..._u2(52), // major
  ..._u2(pool.length + 1), // constant_pool_count
  ...pool.expand((e) => e),
];

void main() {
  final tmp = Directory.systemTemp.createTempSync('hardcoded_v2_test');
  final sep = Platform.pathSeparator;
  final jar = '${tmp.path}${sep}v2.jar';

  final binary = List<int>.generate(4096, (i) => i % 251);
  Map<String, List<int>> baseJar() => {
    'data/x/quest.json': _b(
      '{\n  "description": "Welcome to the Mod",\n'
      '  "count": 1e10,\n  "ratio": 1.0,\n'
      '  "parent":  "item/generated"\n}',
    ),
    'config/ftbquests/quests/chapter.snbt': _b(
      '{\n  title: "Getting Started"\n'
      '  description: [\n    "Collect some wood"\n    "Then craft a table"\n  ]\n'
      '  id: "ABC123"\n}',
    ),
    'com/example/Gui.class': _makeClass([
      _utf8Const('Welcome to the Mod'),
      _utf8Const('net/minecraft/Gui'),
      _utf8Const('Craft %s with Iron'),
      _utf8Const('Code'),
      _utf8Const('Cancel'),
      [7, ..._u2(1)], // CONSTANT_Class → Utf8 #1
    ]),
    'assets/x/textures/big.bin': binary,
  };

  setUp(() => _makeJar(jar, baseJar()));

  group('jsonStringSpans 精确定位', () {
    test('嵌套对象 / 数组 / 转义字符串的路径与区间正确', () {
      final text =
          '{"a":{"b":"Hi"},"lore":["First line","Second line"],'
          '"esc":"say \\"hi\\""}';
      final spans = jsonStringSpans(text);
      expect(spans.containsKey('a.b'), isTrue);
      expect(text.substring(spans['a.b']!.$1, spans['a.b']!.$2), 'Hi');
      expect(
        text.substring(spans['lore.1']!.$1, spans['lore.1']!.$2),
        'Second line',
      );
      expect(spans.containsKey('esc'), isTrue);
    });

    test('数字表示与键顺序不被解析影响', () {
      final spans = jsonStringSpans('{"n":1e10,"d":"Hello"}');
      expect(spans.keys, contains('d'));
      expect(spans.keys, isNot(contains('n')));
    });

    test('escapeForJsonValue 正确转义引号与换行', () {
      expect(escapeForJsonValue('中文'), '中文');
      final e = escapeForJsonValue('说 "你好"\n第二行');
      expect(jsonDecode('"$e"'), '说 "你好"\n第二行');
    });
  });

  group('classUtf8Constants 常量池解析', () {
    final bytes = _makeClass([
      _utf8Const('Welcome to the Mod'),
      _utf8Const('net/minecraft/Gui'),
      _utf8Const('Craft %s with Iron'),
      _utf8Const('Code'),
      _utf8Const('Cancel'),
      [7, ..._u2(1)],
    ]);

    test('提取所有 Utf8 常量且跳过其他 tag', () {
      final list = classUtf8Constants(bytes);
      expect(list, contains('Welcome to the Mod'));
      expect(list, contains('Code'));
      expect(list, hasLength(5));
    });

    test('非 class / 截断文件安全返回', () {
      expect(classUtf8Constants([1, 2, 3, 4]), isEmpty);
      expect(classUtf8Constants(bytes.sublist(0, 15)), isEmpty);
    });

    test('JVM 属性名 / 类名 / 格式串被排除，GUI 词放行', () {
      bool check(String s) =>
          looksLikeClassDisplayText(s, looksLikeDisplayText);
      expect(check('Welcome to the Mod'), isTrue);
      expect(check('Cancel'), isTrue);
      expect(check('Code'), isFalse);
      expect(check('net/minecraft/Gui'), isFalse);
      expect(check('Craft %s with Iron'), isFalse);
      expect(check('LOG_TAG'), isFalse);
      expect(check('SomeRandomField'), isFalse);
    });
  });

  group('scanHardcoded v2 覆盖面', () {
    test('SNBT 单值与数组命中，id 字段不被误翻', () {
      final r = scanHardcoded(jar);
      final sources = r.hits.map((h) => h.source).toSet();
      expect(sources, contains('Getting Started'));
      expect(sources, contains('Collect some wood'));
      expect(sources, contains('Then craft a table'));
      expect(sources, isNot(contains('ABC123')));
      final snbtHits = r.hits.where((h) => h.kind == HardcodedKind.snbt);
      expect(snbtHits.length, 3);
      expect(snbtHits.every((h) => h.spanStart >= 0), isTrue);
    });

    test('.class 常量池只报告，不参与回写', () {
      final r = scanHardcoded(jar);
      final classHits = r.hits
          .where((h) => h.kind == HardcodedKind.classUtf8)
          .toList();
      expect(classHits, isNotEmpty);
      expect(classHits.every((h) => !h.canRewrite), isTrue);
      expect(r.reportOnlyCount, classHits.length);
      expect(r.rewritable.every((h) => h.canRewrite), isTrue);
      expect(r.msg, contains('Java 代码里'));
      // isScannableEntry 仍只表示「可回写文本文件」
      expect(isScannableEntry('com/x/Mod.class'), isFalse);
    });

    test('关闭 class / snbt 扫描时相应命中消失', () {
      final opt = HardcodedScanOptions()
        ..scanClassConstants = false
        ..scanSnbt = false;
      final r = scanHardcoded(jar, options: opt);
      expect(r.hits.any((h) => h.kind == HardcodedKind.classUtf8), isFalse);
      expect(r.hits.any((h) => h.kind == HardcodedKind.snbt), isFalse);
    });

    test('只勾选 class 项时明确拒绝回写', () {
      final r = scanHardcoded(jar);
      final onlyClass = r.hits
          .where((h) => h.kind == HardcodedKind.classUtf8)
          .toList();
      final res = applyHardcodedRewrites(jar, onlyClass, {});
      expect(res.ok, isFalse);
      expect(res.msg, contains('Java 代码内硬编码'));
    });
  });

  group('applyHardcodedRewrites 保真回写', () {
    test('JSON 原缩进 / 键顺序 / 数字表示全部保留', () {
      final r = scanHardcoded(jar);
      final hit = r.rewritable.firstWhere(
        (h) => h.source == 'Welcome to the Mod',
      );
      final before = utf8.decode(readEntry(jar, 'data/x/quest.json'));
      final res = applyHardcodedRewrites(
        jar,
        [hit],
        {'Welcome to the Mod': '欢迎来到本模组'},
      );
      expect(res.ok, isTrue, reason: res.msg);
      final after = utf8.decode(readEntry(jar, 'data/x/quest.json'));
      expect(after, contains('欢迎来到本模组'));
      expect(after, contains('1e10'));
      expect(after, contains('1.0'));
      expect(after, contains('"parent":  "item/generated"'));
      expect(after, contains('\n  "count"'));
      // 除目标值外完全一致
      expect(after.replaceFirst('欢迎来到本模组', 'Welcome to the Mod'), before);
    });

    test('SNBT 数组内多处替换且不破坏结构', () {
      final r = scanHardcoded(jar);
      final snbtHits = r.hits
          .where((h) => h.kind == HardcodedKind.snbt)
          .toList();
      final res = applyHardcodedRewrites(jar, snbtHits, {
        for (final h in snbtHits) h.source: '【译】${h.source}',
      });
      expect(res.ok, isTrue, reason: res.msg);
      final after = utf8.decode(
        readEntry(jar, 'config/ftbquests/quests/chapter.snbt'),
      );
      expect(after, contains('【译】Getting Started'));
      expect(after, contains('【译】Collect some wood'));
      expect(after, contains('【译】Then craft a table'));
      expect(after, contains('id: "ABC123"'));
    });

    test('译文含引号/换行时正确转义，替换后仍是合法 JSON', () {
      final p = '${tmp.path}${sep}escape.json.jar';
      _makeJar(p, {'data/x/a.json': _b('{"description": "Hello World"}')});
      final r = scanHardcoded(p);
      final res = applyHardcodedRewrites(p, r.hits, {
        'Hello World': '说 "你好"\n第二行',
      });
      expect(res.ok, isTrue, reason: res.msg);
      final text = utf8.decode(readEntry(p, 'data/x/a.json'));
      expect(
        (jsonDecode(text) as Map<String, dynamic>)['description'],
        '说 "你好"\n第二行',
      );
    });

    test('二进制条目在回写后字节完全不变', () {
      final r = scanHardcoded(jar);
      final hit = r.rewritable.firstWhere(
        (h) => h.source == 'Welcome to the Mod',
      );
      applyHardcodedRewrites(jar, [hit], {'Welcome to the Mod': '欢迎'});
      expect(readEntry(jar, 'assets/x/textures/big.bin'), equals(binary));
    });

    test('preview 不写盘；术语表命中的条目无需后端译文', () {
      final r = scanHardcoded(jar);
      final hit = r.rewritable.firstWhere(
        (h) => h.source == 'Welcome to the Mod',
      );
      final before = File(jar).readAsBytesSync();
      final res = applyHardcodedRewrites(
        jar,
        [hit],
        {},
        glossary: {'Welcome to the Mod': '欢迎来到本模组'},
        preview: true,
      );
      expect(res.preview, isTrue);
      expect(res.changes, isNotEmpty);
      expect(File(jar).readAsBytesSync(), equals(before));
    });

    test('占位符丢失的译文仍回退原文', () {
      final p = '${tmp.path}${sep}ph.jar';
      _makeJar(p, {
        'data/x/a.json': _b('{"description": "Craft %s with Iron"}'),
      });
      final r = scanHardcoded(p);
      final res = applyHardcodedRewrites(p, r.hits, {
        'Craft %s with Iron': '用铁制作',
      });
      expect(res.warns.any((w) => w.contains('占位符')), isTrue);
      expect(
        utf8.decode(readEntry(p, 'data/x/a.json')),
        contains('Craft %s with Iron'),
      );
    });
  });

  group('deep_scan 兼容层委托新引擎', () {
    test('成功路径仍能汉化 pack.mcmeta', () async {
      final p = '${tmp.path}${sep}legacy.jar';
      _makeJar(p, {
        'pack.mcmeta': _b('{"pack":{"description":"Hello World"}}'),
      });
      final r = await deepScanJar(
        p,
        (flat) async => ({for (final k in flat.keys) k: '【译】$k'}, <String>[]),
      );
      expect(r.ok, isTrue, reason: r.msg);
      expect(r.scanned, 1);
      expect(
        utf8.decode(readEntry(p, 'pack.mcmeta')),
        contains('【译】Hello World'),
      );
    });

    test('preview 模式不写盘', () async {
      final p = '${tmp.path}${sep}legacy_preview.jar';
      _makeJar(p, {
        'pack.mcmeta': _b('{"pack":{"description":"Hello World"}}'),
      });
      final before = File(p).readAsBytesSync();
      final opt = DeepScanOptions()..preview = true;
      final r = await deepScanJar(
        p,
        (flat) async => ({for (final k in flat.keys) k: '【译】$k'}, <String>[]),
        options: opt,
      );
      expect(r.ok, isTrue, reason: r.msg);
      expect(r.preview, isTrue);
      expect(File(p).readAsBytesSync(), equals(before));
    });
  });

  group('Isolate 可运行性（UI 不冻结的前提）', () {
    test('scanHardcoded 可在 Isolate.run 中返回完整结果', () async {
      final r = await Isolate.run(() => scanHardcoded(jar));
      expect(r.ok, isTrue);
      expect(r.hits, isNotEmpty);
      expect(r.reportOnlyCount, greaterThan(0));
    });

    test('applyHardcodedRewrites 可在 Isolate.run 中完成写回', () async {
      final r = scanHardcoded(jar);
      final hit = r.rewritable.firstWhere(
        (h) => h.source == 'Welcome to the Mod',
      );
      final res = await Isolate.run(
        () => applyHardcodedRewrites(
          jar,
          [hit],
          {'Welcome to the Mod': '欢迎来到本模组'},
        ),
      );
      expect(res.ok, isTrue, reason: res.msg);
      expect(
        utf8.decode(readEntry(jar, 'data/x/quest.json')),
        contains('欢迎来到本模组'),
      );
    });
  });
}
