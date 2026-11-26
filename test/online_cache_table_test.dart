// 在线缓存表回归测试：资源获取页联网查到的中文写第三张表，静态表保持只读。
import 'dart:io';

import 'package:mc_localizer_flutter/core/mod_names.dart';
import 'package:mc_localizer_flutter/core/zh_name_store.dart';
import 'package:mc_localizer_flutter/launcher/center_zh_names.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String staticPath;
  late String onlinePath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('online_cache_table_test');
    staticPath = '${tmp.path}${Platform.pathSeparator}$kResourceNamesFileName';
    onlinePath =
        '${tmp.path}${Platform.pathSeparator}$kResourceNamesOnlineFileName';
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('在线缓存表不导入内置对照，可写且跨会话保留', () {
    final online = ZhNameStore(onlinePath, seedBuiltin: false);
    expect(online.lookupEnglishByChinese('JEI物品管理器'), isNull);
    expect(online.save(), isFalse); // 无变更不写盘

    online.remember(
      platform: 'modrinth',
      id: 'cache-1',
      slug: 'cached-mod',
      english: 'Cached Mod',
      chinese: '缓存模组',
    );
    expect(online.save(), isTrue);

    final reopened = ZhNameStore(onlinePath, seedBuiltin: false);
    expect(reopened.lookup('modrinth', 'cache-1'), '缓存模组');
    expect(reopened.lookupEnglishByChinese('缓存模组'), 'cached-mod');
  });

  test('写在线缓存表不污染静态表，也不反向影响', () {
    final staticStore = ZhNameStore(staticPath, readOnly: true);
    staticStore.save();
    final before = File(staticPath).readAsStringSync();

    final online = ZhNameStore(onlinePath, seedBuiltin: false);
    online.remember(
      platform: 'modrinth',
      id: 'cache-1',
      slug: 'cached-mod',
      english: 'Cached Mod',
      chinese: '缓存模组',
    );
    online.save();

    expect(File(staticPath).readAsStringSync(), before);
    expect(ModNameTable.load(onlinePath).length, 1);
    // 静态表没有这条缓存记录。
    expect(staticStore.lookup('modrinth', 'cache-1'), isNull);
  });

  test('lookupMcmodZhNames 先查静态表再查缓存表，均命中不联网', () async {
    final staticStore = ZhNameStore(staticPath, readOnly: true);
    staticStore.save(); // 内置 JEI（slug=jei）

    final online = ZhNameStore(onlinePath, seedBuiltin: false);
    online.remember(
      platform: 'modrinth',
      id: 'cache-1',
      slug: 'cached-mod',
      english: 'Cached Mod',
      chinese: '缓存模组',
    );
    online.save();

    final items = [
      const CenterItem(
          platform: 'modrinth', id: 'jei-1', slug: 'jei', title: 'JEI'),
      const CenterItem(
          platform: 'modrinth',
          id: 'cache-1',
          slug: 'cached-mod',
          title: 'Cached Mod'),
    ];
    final names = await lookupMcmodZhNames(
      items,
      store: staticStore,
      cacheStore: online,
    );
    expect(names['modrinth:jei-1'], 'JEI物品管理器'); // 静态表按 slug 命中
    expect(names['modrinth:cache-1'], '缓存模组'); // 静态表未命中 → 缓存表
  });

  test('静态表中文优先于在线缓存表（同 slug 冲突时）', () async {
    final staticStore = ZhNameStore(staticPath, readOnly: true);
    staticStore.save();

    final online = ZhNameStore(onlinePath, seedBuiltin: false);
    online.remember(
      platform: 'modrinth',
      id: 'jei-1',
      slug: 'jei',
      english: 'JEI',
      chinese: '在线JEI',
    );
    online.save();

    final names = await lookupMcmodZhNames(
      const [
        CenterItem(
            platform: 'modrinth', id: 'jei-1', slug: 'jei', title: 'JEI')
      ],
      store: staticStore,
      cacheStore: online,
    );
    expect(names['modrinth:jei-1'], 'JEI物品管理器');
  });

  test('中文反查兜底到在线缓存表，离线也能解析英文', () async {
    final staticStore = ZhNameStore(staticPath, readOnly: true);
    staticStore.save();

    final online = ZhNameStore(onlinePath, seedBuiltin: false);
    online.remember(
      platform: 'modrinth',
      id: 'cache-1',
      slug: 'cached-mod',
      english: 'Cached Mod',
      chinese: '缓存模组',
    );
    online.save();

    final resolved = await resolveChineseQuery(
      '缓存模组',
      store: staticStore,
      cacheStore: online,
    );
    expect(resolved.english, 'cached-mod');
    expect(resolved.fromLocal, isTrue);
  });
}
