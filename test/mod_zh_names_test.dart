/// 版本管理实例页：模组中文名显示。
/// 用注入缓存避免联网，验证查询词清理 / 缓存命中 / ModEntry 展示优先级。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/center_zh_names.dart';
import 'package:mc_localizer_flutter/launcher/mod_manager.dart';

void main() {
  setUp(() => clearZhNameCacheForTest());

  test('displayName 优先中文名，其次元数据名，最后文件名', () {
    const base = ModEntry(
      fileName: 'jei-1.20.1.jar',
      path: '/mods/jei-1.20.1.jar',
      enabled: true,
      sizeBytes: 100,
      modId: 'jei',
      modName: 'Just Enough Items',
      modVersion: '15.2',
      loaderKind: 'Forge',
      hasZhCn: true,
    );
    expect(base.displayName, 'Just Enough Items');
    final withZh = base.copyWithZhName('JEI物品管理器');
    expect(withZh.displayName, 'JEI物品管理器');
    // copyWith 保留其余字段。
    expect(withZh.fileName, base.fileName);
    expect(withZh.modId, base.modId);
    // 无元数据名时回退文件名（去禁用后缀）。
    const noName = ModEntry(
      fileName: 'sodium.jar.disabled',
      path: '/mods/sodium.jar.disabled',
      enabled: false,
      sizeBytes: 0,
      modId: '',
      modName: '',
      modVersion: '',
      loaderKind: '未知',
      hasZhCn: false,
    );
    expect(noName.displayName, 'sodium.jar');
  });

  test('lookupModZhNames 命中缓存返回中文名，不联网', () async {
    cacheZhNameForTest('Just Enough Items', 'JEI物品管理器');
    cacheZhNameForTest('Sodium', '钠');
    final out = await lookupModZhNames([
      'Just Enough Items (JEI)',
      'Sodium 0.5.8',
    ]);
    expect(out['Just Enough Items'], 'JEI物品管理器');
    expect(out['Sodium'], '钠');
  });

  test('查询词清理：去括号、去版本号、去已有中文', () async {
    // 已有中文的名字不查询。
    cacheZhNameForTest('Mekanism', '通用机械');
    final out = await lookupModZhNames([
      '通用机械 (Mekanism)', // 含中文 → 跳过
      'Mekanism v10.4.5', // 清理版本 → Mekanism
    ]);
    expect(out.length, 1);
    expect(out['Mekanism'], '通用机械');
  });
}
