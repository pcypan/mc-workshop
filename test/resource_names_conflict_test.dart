/// 资源名称对照表的并发写入 / 来源优先级 / 副键与反向索引回归测试。
///
/// 这些用例对应「翻译前哈希锁定写入」与「资源获取页在线写入」互相覆盖的
/// 真实故障场景，修改 ModNameTable 写入语义时必须保持通过。
import 'dart:io';

import 'package:mc_localizer_flutter/core/mod_names.dart';
import 'package:mc_localizer_flutter/core/zh_name_store.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String path;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('resource_names_conflict_test');
    path = '${tmp.path}${Platform.pathSeparator}$kResourceNamesFileName';
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('旧快照保存不抹掉另一入口刚写入的翻译前身份记录', () {
    // 资源获取页先构造并持有快照（这是长生命周期页面）。
    final centerStore = ZhNameStore(path);
    expect(centerStore.save(), isTrue);

    // 批量翻译页在翻译前锁定身份：重新读表、写文件名键、落盘。
    final capture = ModNameTable();
    capture.put(
      'Mekanism.jar',
      const ModNameRecord(
        english: 'Mekanism',
        chinese: '通用机械',
        projectId: 'PID',
        originalSha1: 'sha1-before-translation',
        source: kModNameSourceMcmod,
        updatedAt: 200,
      ),
    );
    expect(capture.save(path), isTrue);

    // 资源获取页稍后查到一个中文名并用旧快照保存。
    centerStore.remember(
      platform: 'modrinth',
      id: 'abc',
      slug: 'sodium',
      english: 'Sodium',
      chinese: '钠',
    );
    expect(centerStore.save(), isTrue);

    final disk = ModNameTable.load(path);
    expect(disk.lookupByFileName('Mekanism.jar')?.originalSha1,
        'sha1-before-translation');
    expect(disk.lookupByFileName('Mekanism.jar')?.chinese, '通用机械');
    expect(disk.lookupResource('modrinth', 'abc')?.chinese, '钠');
    // 保存后本实例也同步到磁盘最新数据，不再用陈旧快照查表。
    expect(centerStore.table.lookupByFileName('Mekanism.jar')?.projectId,
        'PID');
  });

  test('磁盘记录比本实例更新时不倒退覆盖', () {
    final stale = ModNameTable();
    stale.put(
      'a.jar',
      const ModNameRecord(chinese: '旧译名', updatedAt: 100),
    );

    final fresh = ModNameTable();
    fresh.put(
      'a.jar',
      const ModNameRecord(chinese: '新译名', updatedAt: 200),
    );
    expect(fresh.save(path), isTrue);

    // 陈旧实例改的是另一条记录，保存时不应把 a.jar 倒退成旧译名。
    stale.put(
      'b.jar',
      const ModNameRecord(chinese: 'B项目', updatedAt: 50),
    );
    expect(stale.save(path), isTrue);

    final disk = ModNameTable.load(path);
    expect(disk.lookupByFileName('a.jar')?.chinese, '新译名');
    expect(disk.lookupByFileName('b.jar')?.chinese, 'B项目');
  });

  test('中文按来源优先级覆盖，低优先级不能盖掉高优先级', () {
    final t = ModNameTable();
    t.put(
      'a.jar',
      const ModNameRecord(
        chinese: '百科译名',
        source: kModNameSourceMcmod,
      ),
    );
    t.put(
      'a.jar',
      const ModNameRecord(
        chinese: '内置译名',
        source: kModNameSourceBuiltin,
      ),
    );
    expect(t.lookupByFileName('a.jar')?.chinese, '百科译名');

    // 用户自定义来源永不被自动写入覆盖。
    t.put(
      'a.jar',
      const ModNameRecord(
        chinese: '我的译名',
        source: kModNameSourceUser,
      ),
    );
    t.put(
      'a.jar',
      const ModNameRecord(
        chinese: '再次查询',
        source: kModNameSourceMcmod,
      ),
    );
    expect(t.lookupByFileName('a.jar')?.chinese, '我的译名');
  });

  test('无实质变化的重复写入不更新时间戳、不产生写盘需求', () {
    final t = ModNameTable();
    expect(
      t.put(
        'a.jar',
        const ModNameRecord(chinese: '同名', updatedAt: 111),
      ),
      isTrue,
    );
    expect(
      t.put(
        'a.jar',
        const ModNameRecord(chinese: '同名', updatedAt: 222),
      ),
      isFalse,
    );
    expect(t.lookupByFileName('a.jar')?.updatedAt, 111);
  });

  test('副键被更高优先级记录抢占后，旧记录换键不误删别人的索引', () {
    final t = ModNameTable();
    t.put(
      'wiki:jei',
      const ModNameRecord(
        chinese: '内置JEI',
        slug: 'jei',
        source: kModNameSourceBuiltin,
      ),
    );
    t.put(
      'user-jei',
      const ModNameRecord(
        chinese: '我的JEI',
        slug: 'jei',
        source: kModNameSourceUser,
      ),
    );
    expect(t.lookupBySlug('jei')?.chinese, '我的JEI');

    // 内置记录换 slug：清理旧键时发现 jei 已归用户记录，不能删除。
    t.put(
      'wiki:jei',
      const ModNameRecord(slug: 'jei-new', source: kModNameSourceBuiltin),
    );
    expect(t.lookupBySlug('jei')?.chinese, '我的JEI');
    expect(t.lookupBySlug('jei-new')?.chinese, '内置JEI');
  });

  test('低优先级记录不能抢占用户记录占用的副键', () {
    final t = ModNameTable();
    t.put(
      'user-jei',
      const ModNameRecord(
        chinese: '我的JEI',
        slug: 'jei',
        source: kModNameSourceUser,
      ),
    );
    t.put(
      'builtin-jei',
      const ModNameRecord(
        chinese: '内置JEI',
        slug: 'jei',
        source: kModNameSourceBuiltin,
      ),
    );
    expect(t.lookupBySlug('jei')?.chinese, '我的JEI');
  });

  test('中文被改写后旧中文键不再命中反查', () {
    final t = ModNameTable();
    t.put(
      'a.jar',
      const ModNameRecord(
        chinese: '旧名称',
        slug: 'alpha',
        source: kModNameSourceMcmod,
      ),
    );
    expect(t.lookupEnglishByChinese('旧名称'), 'alpha');
    t.put(
      'a.jar',
      const ModNameRecord(
        chinese: '全新名称',
        source: kModNameSourceMcmod,
      ),
    );
    expect(t.lookupEnglishByChinese('全新名称'), 'alpha');
    expect(t.lookupEnglishByChinese('旧名称'), isNull);
  });
}
