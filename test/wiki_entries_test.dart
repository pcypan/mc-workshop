/// 内置 WikiEntries 对照数据：导入 resource_names.json、中文反查、离线中文检索。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/mod_names.dart';
import 'package:mc_localizer_flutter/core/resource_names_builtin.dart';
import 'package:mc_localizer_flutter/core/wiki_entries_builtin.dart';
import 'package:mc_localizer_flutter/core/zh_name_store.dart';
import 'package:mc_localizer_flutter/launcher/center_zh_names.dart';

void main() {
  late Directory tmp;
  late String path;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('wiki_entries_test');
    path = '${tmp.path}${Platform.pathSeparator}$kResourceNamesFileName';
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('内置对照解析出上万条纯对照记录，不含热度编码', () {
    final table = parseBuiltinWikiEntries();
    expect(table.length, greaterThan(10000));
    expect(table['wiki:jei']?.chinese, 'JEI物品管理器');
    expect(table['wiki:industrial-craft']?.english, 'Industrial Craft 2');
    expect(table.values.every((r) => r.chinese.isNotEmpty), isTrue);
    expect(
      table.values.every(
        (r) => !r.chinese.contains('3w') && !r.slug.contains("'"),
      ),
      isTrue,
    );
  });

  test('首次构造 ZhNameStore 即导入内置对照并写盘，二次打开不重复写', () {
    final store = ZhNameStore(path);
    expect(store.save(), isTrue);
    final decoded = jsonDecode(File(path).readAsStringSync()) as Map;
    expect(decoded['builtinWiki'], kBuiltinResourceVersion);
    final records = decoded['records'] as Map;
    expect(records.length, greaterThan(10000));
    expect(records.containsKey('wiki:jei'), isTrue);

    final reopened = ZhNameStore(path);
    expect(reopened.save(), isFalse);
  });

  test('用户来源记录不被内置对照覆盖', () {
    final seeded = ModNameTable();
    seeded.put(
      'wiki:jei',
      const ModNameRecord(
        chinese: '我的JEI',
        slug: 'jei',
        source: kModNameSourceUser,
      ),
    );
    expect(seeded.save(path), isTrue);

    final store = ZhNameStore(path);
    expect(store.table.lookupBySlug('jei')?.chinese, '我的JEI');
    expect(store.lookupEnglishByChinese('我的JEI'), 'jei');
  });

  test('中文反查命中英文 slug，繁体输入也能命中', () {
    final table = ModNameTable();
    table.putAll(parseBuiltinWikiEntries());
    expect(table.lookupEnglishByChinese('工业时代2'), 'industrial-craft');
    expect(table.lookupEnglishByChinese('工業時代2'), 'industrial-craft');
    expect(table.lookupEnglishByChinese('JEI物品管理器'), 'jei');
    expect(table.lookupEnglishByChinese('钠'), 'sodium');
    expect(table.lookupEnglishByChinese('不存在的模组xyz'), isNull);
  });

  test('文件名提取 slug 候选：去扩展名、版本号与加载器', () {
    expect(modSlugCandidates('jei-1.20.1.jar'), contains('jei'));
    expect(
      modSlugCandidates('industrial-craft-2-1.20.1-fabric.jar'),
      contains('industrial-craft'),
    );
    expect(modSlugCandidates('Sodium_Extra-0.5.3.zip'), contains('sodium-extra'));
    expect(modSlugCandidates('jei-1.20.1.jar.disabled'), contains('jei'));
  });

  test('已装 mod 按文件名即可命中内置对照中文名', () {
    final table = ModNameTable();
    table.putAll(parseBuiltinWikiEntries());
    expect(
      table.lookupByFileNameOrSlug('jei-1.20.1-forge.jar')?.chinese,
      'JEI物品管理器',
    );
    expect(
      table.lookupByFileNameOrSlug('industrial-craft-2-1.20.1.jar')?.chinese,
      '工业时代2',
    );
    expect(table.lookupByFileNameOrSlug('unknown-mod-1.0.jar'), isNull);
  });

  test('文件名精确记录优先于内置 slug 对照', () {
    final table = ModNameTable();
    table.putAll(parseBuiltinWikiEntries());
    table.put(
      'jei-1.20.1.jar',
      const ModNameRecord(
        chinese: '我的JEI',
        slug: 'jei',
        source: kModNameSourceUser,
      ),
    );
    expect(
      table.lookupByFileNameOrSlug('jei-1.20.1.jar')?.chinese,
      '我的JEI',
    );
  });

  test('MOD 管理页首次读表也会导入内置对照', () {
    final store = ZhNameStore(path);
    expect(store.save(), isTrue);
    final reopened = ZhNameStore(path);
    expect(
      reopened.table.lookupByFileNameOrSlug('jei-1.20.1.jar')?.chinese,
      'JEI物品管理器',
    );
  });

  test('中文检索本地命中时直接返回英文词，无需联网', () async {
    final store = ZhNameStore(path);
    final resolved = await resolveChineseQuery('JEI物品管理器', store: store);
    expect(resolved.fromLocal, isTrue);
    expect(resolved.english, 'jei');
    expect(resolved.notice, isEmpty);
  });
}
