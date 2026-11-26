/// 全量内置对照数据（PCL WikiEntries + MC百科爬取）固化回归测试。
///
/// 覆盖：新用户首次启动得到全量、MC百科独有词条可反查、老用户已有表不被覆盖、
/// 版本标记落盘避免重复导入、来源优先级保持。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/mod_names.dart';
import 'package:mc_localizer_flutter/core/resource_names_builtin.dart';
import 'package:mc_localizer_flutter/core/zh_name_store.dart';

void main() {
  late Directory tmp;
  late String path;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('resource_builtin_test');
    path = '${tmp.path}${Platform.pathSeparator}$kResourceNamesFileName';
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('内置数据含三万多条，覆盖 wiki 与 center:mcmod 两类键', () {
    final data = parseBuiltinResourceNames();
    expect(data.length, greaterThan(30000));
    expect(data.containsKey('wiki:jei'), isTrue);
    expect(data.containsKey('center:mcmod:3144'), isTrue);
    expect(data.values.every((r) => r.chinese.isNotEmpty), isTrue);
  });

  test('MC百科独有词条（不在旧 WikiEntries 里）已内置并可反查', () {
    final data = parseBuiltinResourceNames();
    // 这三条只在 MC百科爬取数据里，旧版仅 WikiEntries 时查不到。
    for (final slug in ['alchemistry', 'bettertp', 'borderless-window']) {
      final rec = data['wiki:$slug'];
      expect(rec, isNotNull, reason: 'wiki:$slug 应内置');
      expect(rec!.chinese.isNotEmpty, isTrue);
      expect(rec.source, kModNameSourceMcmod);
    }
    expect(data['wiki:alchemistry']?.chinese, '炼金术/化学');
  });

  test('新用户首次导入写全量数据并落版本标记，二次打开不重复写', () {
    final store = ZhNameStore(path);
    expect(store.save(), isTrue);
    final decoded = jsonDecode(File(path).readAsStringSync()) as Map;
    expect(decoded['builtinWiki'], kBuiltinResourceVersion);
    final records = decoded['records'] as Map;
    expect(records.length, greaterThan(30000));
    expect(records.containsKey('wiki:alchemistry'), isTrue);
    expect(records.containsKey('center:mcmod:3144'), isTrue);

    final reopened = ZhNameStore(path);
    expect(reopened.save(), isFalse);
  });

  test('老用户旧版表升级时补缺，不改已有用户译名', () {
    final old = ModNameTable();
    // 模拟旧版：只有少量 builtin 记录 + 一条用户手动译名，版本标记为 1。
    old.put(
      'wiki:jei',
      const ModNameRecord(
        english: 'JEI',
        chinese: '旧版JEI',
        slug: 'jei',
        source: kModNameSourceBuiltin,
      ),
    );
    old.put(
      'wiki:alchemistry',
      const ModNameRecord(
        chinese: '我的炼金',
        slug: 'alchemistry',
        source: kModNameSourceUser,
      ),
    );
    old.markBuiltinImported(1);
    expect(old.save(path), isTrue);

    final store = ZhNameStore(path);
    expect(store.save(), isTrue);
    // 版本标记升到新值。
    final decoded = jsonDecode(File(path).readAsStringSync()) as Map;
    expect(decoded['builtinWiki'], kBuiltinResourceVersion);
    // 旧的 builtin 记录不被跳过的原因是新数据优先级更高时会被覆盖；
    // 这里 JEI 旧记录是 builtin、新数据是 mcmod，中文应更新。
    expect(store.table.lookupBySlug('jei')?.chinese, 'JEI物品管理器');
    // 用户手动译名始终保留。
    expect(store.table.lookupBySlug('alchemistry')?.chinese, '我的炼金');
    // 旧版没有的 center 键被补齐。
    expect(store.table.lookupByFileName('center:mcmod:3144'), isNotNull);
    // 全量补齐。
    expect(store.table.length, greaterThan(30000));
  });

  test('记录已全部存在但版本旧时仍写一次版本标记，避免重复导入', () {
    final full = parseBuiltinResourceNames();
    final seeded = ModNameTable();
    for (final entry in full.entries) {
      seeded.put(entry.key, entry.value);
    }
    seeded.markBuiltinImported(1);
    expect(seeded.save(path), isTrue);

    final store = ZhNameStore(path);
    // 即使没有新增记录，版本升级也应落盘一次。
    expect(store.save(), isTrue);
    final decoded = jsonDecode(File(path).readAsStringSync()) as Map;
    expect(decoded['builtinWiki'], kBuiltinResourceVersion);

    final reopened = ZhNameStore(path);
    expect(reopened.save(), isFalse);
  });

  test('内置数据尊重来源优先级：重复导入不覆盖 user', () {
    final table = ModNameTable();
    table.put(
      'wiki:jei',
      const ModNameRecord(
        chinese: '用户自定义JEI',
        slug: 'jei',
        source: kModNameSourceUser,
      ),
    );
    // 模拟升级重新导入全量内置数据。
    for (final entry in parseBuiltinResourceNames().entries) {
      table.put(entry.key, entry.value);
    }
    expect(table.lookupBySlug('jei')?.chinese, '用户自定义JEI');
    // 其余记录正常补齐。
    expect(table.length, greaterThan(30000));
  });
}
