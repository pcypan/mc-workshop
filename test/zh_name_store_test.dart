// 资源获取页中文名持久化：按项目 id / slug 命中、回写落盘、用户来源保护。
import 'dart:io';

import 'package:mc_localizer_flutter/core/mod_names.dart';
import 'package:mc_localizer_flutter/core/zh_name_store.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String path;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('zh_name_store_test');
    path = '${tmp.path}${Platform.pathSeparator}$kResourceNamesFileName';
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('记住中文名后跨实例仍可查，按平台 id 与 slug 都能命中', () {
    final store = ZhNameStore(path);
    store.remember(
      platform: 'modrinth',
      id: 'uUDgN7oF',
      slug: 'jei',
      english: 'Just Enough Items',
      chinese: 'JEI物品管理器',
    );
    expect(store.save(), isTrue);

    final reopened = ZhNameStore(path);
    expect(reopened.lookup('modrinth', 'uUDgN7oF'), 'JEI物品管理器');
    expect(reopened.lookup('modrinth', 'unknown-id', 'JEI'), 'JEI物品管理器');
    expect(reopened.lookup('curseforge', 'uUDgN7oF'), isNull);
  });

  test('首次导入内置对照后，无新增变更不重复写盘', () {
    final store = ZhNameStore(path);
    expect(store.save(), isTrue);
    expect(File(path).existsSync(), isTrue);
    expect(store.save(), isFalse);
  });

  test('用户来源的记录不会被自动查询覆盖', () {
    final table = ModNameTable();
    table.put(
      table.resourceKey('modrinth', 'uUDgN7oF'),
      const ModNameRecord(
        chinese: '我的JEI',
        slug: 'jei',
        source: kModNameSourceUser,
      ),
    );
    expect(table.save(path), isTrue);

    final store = ZhNameStore(path);
    expect(store.lookup('modrinth', 'uUDgN7oF', 'jei'), '我的JEI');
    store.remember(
      platform: 'modrinth',
      id: 'uUDgN7oF',
      slug: 'jei',
      english: 'Just Enough Items',
      chinese: 'JEI物品管理器',
    );
    store.save();
    expect(ZhNameStore(path).lookup('modrinth', 'uUDgN7oF', 'jei'), '我的JEI');
  });

  test('空中文名不落表，损坏文件静默回退', () {
    final store = ZhNameStore(path);
    store.remember(
      platform: 'modrinth',
      id: 'x',
      slug: 'x',
      english: 'X',
      chinese: '',
    );
    store.save();
    expect(ModNameTable.load(path).lookupResource('modrinth', 'x'), isNull);

    File(path).writeAsStringSync('not json');
    expect(ZhNameStore(path).lookup('modrinth', 'x'), isNull);
  });
}
