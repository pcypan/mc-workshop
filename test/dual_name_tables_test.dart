// 双表架构回归测试：静态表固定只读，动态表承接翻译/回写，MOD 管理两表优先级。
import 'dart:io';

import 'package:mc_localizer_flutter/core/mod_names.dart';
import 'package:mc_localizer_flutter/core/zh_name_store.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String staticPath;
  late String modsPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('dual_name_tables_test');
    staticPath = '${tmp.path}${Platform.pathSeparator}$kResourceNamesFileName';
    modsPath = '${tmp.path}${Platform.pathSeparator}$kModsNameFileName';
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('静态表只读：在线结果不落盘，内置对照仍可首次初始化', () {
    final store = ZhNameStore(staticPath, readOnly: true);
    // 首次构造会补一次内置对照落盘。
    expect(store.save(), isTrue);
    expect(File(staticPath).existsSync(), isTrue);
    expect(store.lookupEnglishByChinese('JEI物品管理器'), 'jei');

    // 只读模式下 remember 被吞掉，save 也不产生变更。
    store.remember(
      platform: 'modrinth',
      id: 'online-1',
      slug: 'online-mod',
      english: 'Online Mod',
      chinese: '在线模组',
    );
    expect(store.save(), isFalse);

    final reopened = ZhNameStore(staticPath, readOnly: true);
    expect(reopened.lookup('modrinth', 'online-1'), isNull);
  });

  test('动态表不导入内置对照，可写且跨会话保留', () {
    final store = ZhNameStore(modsPath, seedBuiltin: false);
    expect(store.lookupEnglishByChinese('JEI物品管理器'), isNull);
    expect(store.save(), isFalse); // 无变更不写盘

    store.putRecord(
      'jei-1.20.1.jar',
      const ModNameRecord(
        english: 'Just Enough Items',
        chinese: '物品管理器',
        modId: 'jei',
        originalSha1: 'sha1-locked',
      ),
    );
    expect(store.save(), isTrue);

    final reopened = ZhNameStore(modsPath, seedBuiltin: false);
    expect(reopened.table.lookupByFileName('jei-1.20.1.jar')?.originalSha1,
        'sha1-locked');
    expect(File(staticPath).existsSync(), isFalse); // 未触碰静态表
  });

  test('MOD 管理两表优先级：动态表命中优先于静态表内置对照', () {
    // 静态表有内置 JEI 对照。
    final staticStore = ZhNameStore(staticPath, readOnly: true);
    staticStore.save();
    expect(
      staticStore.table.lookupByFileNameOrSlug('jei-1.20.1.jar')?.chinese,
      'JEI物品管理器',
    );

    // 动态表存有翻译锁定的另一个译名。
    final modsStore = ZhNameStore(modsPath, seedBuiltin: false);
    modsStore.putRecord(
      'jei-1.20.1.jar',
      const ModNameRecord(
        chinese: '我的JEI',
        source: kModNameSourceUser,
      ),
    );

    // 模拟 launcher_tab 的查询顺序：先动态、再静态。
    final dynamicRec = modsStore.table.lookupByFileNameOrSlug('jei-1.20.1.jar');
    final picked = (dynamicRec != null && dynamicRec.chinese.isNotEmpty)
        ? dynamicRec
        : staticStore.table.lookupByFileNameOrSlug('jei-1.20.1.jar');
    expect(picked?.chinese, '我的JEI');

    // 动态表没有的 mod 能兜底到静态表。
    final fallback =
        modsStore.table.lookupByFileNameOrSlug('sodium-0.5.8.jar');
    final sodium = (fallback != null && fallback.chinese.isNotEmpty)
        ? fallback
        : staticStore.table.lookupByFileNameOrSlug('sodium-0.5.8.jar');
    expect(sodium?.chinese, '钠');
  });

  test('两张表互不干扰：写动态表不会污染静态表内容', () {
    final staticStore = ZhNameStore(staticPath, readOnly: true);
    staticStore.save();
    final before = File(staticPath).readAsStringSync();

    final modsStore = ZhNameStore(modsPath, seedBuiltin: false);
    for (var i = 0; i < 20; i++) {
      modsStore.putRecord(
        'mod-$i.jar',
        ModNameRecord(chinese: '模组$i', originalSha1: 'h$i'),
      );
    }
    modsStore.save();

    expect(File(staticPath).readAsStringSync(), before);
    expect(ModNameTable.load(modsPath).length, 20);
  });
}
