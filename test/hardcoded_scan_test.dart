// 硬编码英文扫描核心测试：覆盖过滤规则、覆盖面、回写精度、占位符保护。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/hardcoded_scan.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart'
    show readEntry, restoreHardcodedBackup;
import 'package:test/test.dart';

/// 用内存内容构造一个测试 jar
void _makeJar(String path, Map<String, String> entries) {
  final archive = Archive();
  entries.forEach((name, text) {
    final bytes = utf8.encode(text);
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  final encoded = ZipEncoder().encode(archive);
  File(path).writeAsBytesSync(encoded!);
}

String _read(String jarPath, String entry) =>
    utf8.decode(readEntry(jarPath, entry));

/// 构造一个覆盖面完整的测试 jar
Map<String, String> _fullJarEntries() => {
  'assets/examplemod/lang/en_us.json': '{"item.example.name":"Iron Ingot"}',
  'pack.mcmeta':
      '{"pack":{"description":"Example Resource Pack","pack_format":15}}',
  'data/examplemod/advancements/root.json': jsonEncode({
    'display': {
      'icon': {'item': 'minecraft:stone'},
      'title': {'text': 'Welcome to the Mod'},
      'description': {'text': 'Start your journey'},
    },
    'criteria': {'trigger': 'minecraft:impossible'},
  }),
  'data/examplemod/recipes/magic.json': jsonEncode({
    'display': {'Name': 'Magic Sword'},
    'result': {'item': 'minecraft:stone'},
  }),
  'fabric.mod.json': jsonEncode({
    'id': 'examplemod',
    'name': 'Example Mod',
    'description': 'A mod that adds new blocks and items',
  }),
  'META-INF/mods.toml':
      'modId="examplemod"\ndisplayName="Example Mod"\n'
      'description="A sample mod for testing"\n',
  'kubejs/client_scripts/tooltip.js':
      "Item.tooltip('A shiny stone');\n"
      "event.add('minecraft:stone', 'stone_block');\n",
  'assets/examplemod/models/item/example.json': '{"parent":"item/generated"}',
  'com/example/Mod.class': 'binary-not-text',
};

void main() {
  // 每个测试独立临时目录：此前所有测试共享一个目录，回写测试产生的
  // .jar.disabled 备份会与后续测试的 setUp 竞争，造成偶发失败。
  late Directory tmp;
  late String sep;
  late String jar;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('hardcoded_scan_test');
    sep = Platform.pathSeparator;
    jar = '${tmp.path}${sep}sample.jar';
    _makeJar(jar, _fullJarEntries());
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  group('looksLikeDisplayText 误报过滤', () {
    test('正常英文显示文本通过', () {
      expect(looksLikeDisplayText('Welcome to the Mod'), isTrue);
      expect(looksLikeDisplayText('Iron Ingot'), isTrue);
      expect(looksLikeDisplayText('Magic Sword'), isTrue);
      expect(looksLikeDisplayText('Start your journey'), isTrue);
    });

    test('命名空间 ID / 注册名 / 版本号被过滤', () {
      expect(looksLikeDisplayText('minecraft:stone'), isFalse);
      expect(looksLikeDisplayText('stone_block'), isFalse);
      expect(looksLikeDisplayText('1.20.1'), isFalse);
      expect(looksLikeDisplayText('true'), isFalse);
    });

    test('中文 / 路径 / URL / 转义 / 文本组件被过滤', () {
      expect(looksLikeDisplayText('你好世界'), isFalse);
      expect(looksLikeDisplayText('assets/icon.png'), isFalse);
      expect(looksLikeDisplayText('https://example.com/page'), isFalse);
      expect(looksLikeDisplayText('some\\path'), isFalse);
      expect(looksLikeDisplayText('{"text":"hello"}'), isFalse);
    });

    test('空串 / 超长 / 纯数字被过滤', () {
      expect(looksLikeDisplayText(''), isFalse);
      expect(looksLikeDisplayText('A' * 301), isFalse);
      expect(looksLikeDisplayText('42'), isFalse);
    });
  });

  group('isScannableEntry 文件筛选', () {
    test('可扫描的文本文件', () {
      expect(isScannableEntry('pack.mcmeta'), isTrue);
      expect(isScannableEntry('data/x/advancements/a.json'), isTrue);
      expect(isScannableEntry('fabric.mod.json'), isTrue);
      expect(isScannableEntry('META-INF/mods.toml'), isTrue);
      expect(isScannableEntry('kubejs/client_scripts/a.js'), isTrue);
      expect(isScannableEntry('scripts/test.zs'), isTrue);
    });

    test('语言文件与二进制 / 签名文件被排除', () {
      expect(isScannableEntry('assets/x/lang/en_us.json'), isFalse);
      expect(isScannableEntry('assets/x/lang/zh_cn.lang'), isFalse);
      expect(isScannableEntry('META-INF/MOD.SF'), isFalse);
      expect(isScannableEntry('com/x/Mod.class'), isFalse);
      expect(isScannableEntry('data/'), isFalse);
    });
  });

  group('scanHardcoded 扫描结果', () {
    test('命中各类硬编码英文并排除语言文件', () {
      final r = scanHardcoded(jar);
      expect(r.ok, isTrue);
      final sources = r.hits.map((h) => h.source).toSet();
      expect(sources, contains('Example Resource Pack'));
      expect(sources, contains('Welcome to the Mod'));
      expect(sources, contains('Start your journey'));
      expect(sources, contains('Magic Sword'));
      expect(sources, contains('A mod that adds new blocks and items'));
      expect(sources, contains('A sample mod for testing'));
      expect(sources, contains('A shiny stone'));
      // 语言文件不参与；命名空间 ID / mod 名 / 作者字段不误翻
      expect(sources, isNot(contains('Iron Ingot')));
      expect(sources, isNot(contains('minecraft:stone')));
      expect(sources, isNot(contains('minecraft:impossible')));
      expect(sources, isNot(contains('Example Mod')));
      expect(sources, isNot(contains('stone_block')));
    });

    test('命中项带可回写的 jsonPath / span', () {
      final r = scanHardcoded(jar);
      final title = r.hits.firstWhere((h) => h.source == 'Welcome to the Mod');
      expect(title.kind, HardcodedKind.json);
      expect(title.jsonPath.join('.'), 'display.title.text');

      final name = r.hits.firstWhere((h) => h.source == 'Magic Sword');
      expect(name.field, 'display.Name');
      expect(name.jsonPath.join('.'), 'display.Name');

      final script = r.hits.firstWhere((h) => h.source == 'A shiny stone');
      expect(script.kind, HardcodedKind.script);
      expect(script.spanStart, greaterThanOrEqualTo(0));

      final toml = r.hits.firstWhere(
        (h) => h.source == 'A sample mod for testing',
      );
      expect(toml.kind, HardcodedKind.toml);
    });

    test('唯一原文数 <= 命中处数（去重生效）', () {
      final r = scanHardcoded(jar);
      expect(r.uniqueSources, lessThanOrEqualTo(r.hits.length));
      expect(r.filesScanned, greaterThan(0));
    });

    test('关闭 scanScripts / scanModMeta 时相应命中消失', () {
      final opt = HardcodedScanOptions()
        ..scanScripts = false
        ..scanModMeta = false;
      final r = scanHardcoded(jar, options: opt);
      final sources = r.hits.map((h) => h.source).toSet();
      expect(sources, isNot(contains('A shiny stone')));
      expect(sources, isNot(contains('A sample mod for testing')));
      expect(sources, contains('Welcome to the Mod'));
    });

    test('无硬编码文本时返回空结果', () {
      final emptyJar = '${tmp.path}${sep}empty.jar';
      _makeJar(emptyJar, {
        'assets/x/lang/en_us.json': '{"a":"Hello"}',
        'assets/x/models/item/a.json': '{"parent":"item/generated"}',
      });
      final r = scanHardcoded(emptyJar);
      expect(r.ok, isTrue);
      expect(r.hits, isEmpty);
      expect(r.msg, contains('未发现'));
    });

    test('损坏 jar 返回 ok=false 不抛异常', () {
      final bad = '${tmp.path}${sep}bad.jar';
      File(bad).writeAsBytesSync([1, 2, 3, 4]);
      final r = scanHardcoded(bad);
      expect(r.ok, isFalse);
    });
  });

  group('applyHardcodedTranslations 回写', () {
    Future<(Map<String, String>, List<String>)> mockBackend(
      Map<String, String> flat,
    ) async {
      return ({for (final k in flat.keys) k: '【译】$k'}, <String>[]);
    }

    test('回写后各文件被精确改写，专名与其他条目保持不变', () async {
      final r = scanHardcoded(jar);
      final result = await applyHardcodedTranslations(jar, r.hits, mockBackend);
      expect(result.ok, isTrue, reason: result.msg);
      expect(result.filesModified, greaterThanOrEqualTo(5));
      expect(result.changes, isNotEmpty);

      final pack = _read(jar, 'pack.mcmeta');
      expect(pack, contains('【译】Example Resource Pack'));
      expect(pack, contains('pack_format'));

      final adv = _read(jar, 'data/examplemod/advancements/root.json');
      expect(adv, contains('【译】Welcome to the Mod'));
      expect(adv, contains('【译】Start your journey'));
      expect(adv, contains('minecraft:stone')); // 图标 ID 未被改动

      final recipe = _read(jar, 'data/examplemod/recipes/magic.json');
      expect(recipe, contains('【译】Magic Sword'));

      final fabric = _read(jar, 'fabric.mod.json');
      expect(fabric, contains('【译】A mod that adds new blocks and items'));
      expect(fabric, contains('Example Mod')); // mod 名不翻

      final toml = _read(jar, 'META-INF/mods.toml');
      expect(toml, contains('【译】A sample mod for testing'));
      expect(toml, contains('displayName="Example Mod"')); // 品牌名不翻

      final js = _read(jar, 'kubejs/client_scripts/tooltip.js');
      expect(js, contains('【译】A shiny stone'));
      expect(js, contains('minecraft:stone'));

      // 语言文件与模型文件完全未被改动
      expect(
        _read(jar, 'assets/examplemod/lang/en_us.json'),
        '{"item.example.name":"Iron Ingot"}',
      );
      expect(
        _read(jar, 'assets/examplemod/models/item/example.json'),
        '{"parent":"item/generated"}',
      );
    });

    test('写回前生成 .jar.disabled，且可还原到最初版本', () async {
      final r = scanHardcoded(jar);
      final original = File(jar).readAsBytesSync();
      final result = await applyHardcodedTranslations(jar, r.hits, mockBackend);
      expect(result.ok, isTrue);
      expect(result.backupPath, endsWith('.jar.disabled'));
      expect(File(result.backupPath!).existsSync(), isTrue);
      expect(File(jar).readAsBytesSync(), isNot(equals(original)));

      final (ok, msg) = restoreHardcodedBackup(jar);
      expect(ok, isTrue, reason: msg);
      expect(File(jar).readAsBytesSync(), equals(original));
    });

    test('回写后重新扫描不再命中已汉化文本', () async {
      final r = scanHardcoded(jar);
      final result = await applyHardcodedTranslations(jar, r.hits, mockBackend);
      expect(result.ok, isTrue, reason: result.msg);
      final after = scanHardcoded(jar);
      final sources = after.hits.map((h) => h.source).toSet();
      expect(sources, isNot(contains('Welcome to the Mod')));
      expect(sources, isNot(contains('Magic Sword')));
      expect(sources, isNot(contains('A shiny stone')));
      expect(sources, isNot(contains('A sample mod for testing')));
      // 未翻译的专名/ID 本来就不命中，仍不命中
      expect(sources, isNot(contains('Example Mod')));
    });

    test('preview 返回变更但不写磁盘', () async {
      final r = scanHardcoded(jar);
      final before = File(jar).readAsBytesSync();
      final result = await applyHardcodedTranslations(
        jar,
        r.hits,
        mockBackend,
        preview: true,
      );
      expect(result.ok, isTrue);
      expect(result.preview, isTrue);
      expect(result.changes, isNotEmpty);
      expect(File(jar).readAsBytesSync(), equals(before));
    });

    test('占位符丢失的译文回退原文', () async {
      final pJar = '${tmp.path}${sep}placeholder.jar';
      _makeJar(pJar, {
        'pack.mcmeta': '{"pack":{"description":"Craft %s with Iron"}}',
      });
      final r = scanHardcoded(pJar);
      expect(r.hits, hasLength(1));
      final result = await applyHardcodedTranslations(
        pJar,
        r.hits,
        (flat) async => ({'Craft %s with Iron': '用铁制作'}, <String>[]),
      );
      expect(result.warns.any((w) => w.contains('占位符')), isTrue);
      expect(_read(pJar, 'pack.mcmeta'), contains('Craft %s with Iron'));
    });

    test('译文无中文时不写入', () async {
      final r = scanHardcoded(jar);
      final result = await applyHardcodedTranslations(
        jar,
        r.hits,
        (flat) async => ({for (final k in flat.keys) k: k}, <String>[]),
      );
      expect(result.ok, isTrue);
      expect(result.changes, isEmpty);
      expect(result.msg, contains('没有可写入的译文'));
    });

    test('术语表精确命中的条目无需调用后端', () async {
      final r = scanHardcoded(jar);
      var called = false;
      final result = await applyHardcodedTranslations(
        jar,
        [r.hits.firstWhere((h) => h.source == 'Welcome to the Mod')],
        (flat) async {
          called = true;
          return ({for (final k in flat.keys) k: '【译】$k'}, <String>[]);
        },
        glossary: {'Welcome to the Mod': '欢迎来到本模组'},
      );
      expect(called, isFalse);
      expect(result.ok, isTrue);
      expect(
        _read(jar, 'data/examplemod/advancements/root.json'),
        contains('欢迎来到本模组'),
      );
    });

    test('空勾选返回错误', () async {
      final result = await applyHardcodedTranslations(jar, [], mockBackend);
      expect(result.ok, isFalse);
      expect(result.msg, contains('未勾选'));
    });

    test('只勾选一项时其他字段不动', () async {
      final r = scanHardcoded(jar);
      final one = [r.hits.firstWhere((h) => h.source == 'Magic Sword')];
      final result = await applyHardcodedTranslations(jar, one, mockBackend);
      expect(result.ok, isTrue);
      expect(_read(jar, 'pack.mcmeta'), contains('Example Resource Pack'));
      expect(
        _read(jar, 'data/examplemod/recipes/magic.json'),
        contains('【译】Magic Sword'),
      );
    });
  });
}
