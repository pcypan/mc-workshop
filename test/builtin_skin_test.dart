import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/builtin_skin_service.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => BuiltinSkinCatalog.resetCacheForTesting());

  test('英文名搜索大小写不敏感且空词匹配全部', () {
    expect(skinNameMatches('Maple Hoodie', 'maple'), isTrue);
    expect(skinNameMatches('Maple Hoodie', 'MAPLE HOODIE'), isTrue);
    expect(skinNameMatches('Maple Hoodie', ' hoodie '), isTrue);
    expect(skinNameMatches('Maple Hoodie', 'knight'), isFalse);
    expect(skinNameMatches('Maple Hoodie', ''), isTrue);
    expect(skinNameMatches('Maple Hoodie', '   '), isTrue);
  });

  test('内置皮肤清单可读取且模型解析正确', () async {
    final list = await BuiltinSkinCatalog.load();
    expect(list.length, 114);
    expect(list.any((s) => s.file == 'maple-hoodie.png'), isTrue);
    expect(
      list.firstWhere((s) => s.file == 'rainy-day.png').skinModel,
      SkinModel.slim,
    );
    expect(list.where((s) => s.source == 'MC Seed Maps').length, 58);
    expect(list.where((s) => s.source == 'MC 汉化启动器').length, 56);
    // v9 标准新作的 14 张必须都在清单里。
    for (final file in const [
      'nova-captain.png',
      'neon-ronin.png',
      'mars-ranger.png',
      'quantum-sentinel.png',
      'sylvan-ranger.png',
      'frost-mage.png',
      'ember-dragonknight.png',
      'astral-priest.png',
      'ultraman-tiga.png',
      'ultraman-zero.png',
      'ultraman-taro.png',
      'ultraman-classic.png',
      'frost-knight-v9.png',
      'cyber-mechanic-v9.png',
    ]) {
      expect(list.any((s) => s.file == file), isTrue, reason: file);
    }
    // 四个分类的分布（新增科幻/魔幻与奥特曼后不再各 25）。
    expect(list.where((s) => s.category == 'casual-and-cozy').length, 25);
    expect(
      list.where((s) => s.category == 'explorers-and-adventurers').length,
      25,
    );
    expect(list.where((s) => s.category == 'knights-and-warriors').length, 30);
    expect(list.where((s) => s.category == 'sci-fi-and-tech').length, 34);
  });

  test('原创皮肤纹样是少数点缀，不是默认装饰', () {
    final recipes = jsonDecode(
      File('tools/builtin_recipes.json').readAsStringSync(),
    ) as List;
    final patterned = recipes.where((r) {
      final sections = (r as Map)['recipe'] as Map;
      return ['body', 'arms', 'legs'].any((part) {
        final section = sections[part] as Map?;
        final p = section?['pattern'];
        return p is String && p.isNotEmpty && p != 'none';
      });
    }).toList();
    // 42 张里只保留有明确服饰依据的少数花纹（开衫 / 睡衣 / 围裙 / 针织 / 水手）。
    expect(patterned.length, lessThanOrEqualTo(10));
    expect(patterned.length, greaterThan(0), reason: '纹样系统仍要有示例');
  });

  test('生成器原创皮肤的披风随内置皮肤一起导入', () async {
    final dir = await Directory.systemTemp.createTemp('builtin_cape_test_');
    addTearDown(() => dir.delete(recursive: true));

    final lib = SkinLibrary('${dir.path}${Platform.pathSeparator}skins');
    await lib.load();
    final list = await BuiltinSkinCatalog.load();
    final lancer = list.firstWhere((s) => s.file == 'crimson-lancer.png');
    expect(lancer.cape, 'crimson-lancer_cape.png');

    final entry = await BuiltinSkinCatalog.importInto(lib, lancer);
    // importBytes 用皮肤显示名生成披风文件名，与清单里的资源名不同。
    expect(entry.capeFileName, 'Crimson Lancer_cape.png');
    expect(File('${lib.rootDir}${Platform.pathSeparator}${entry.capeFileName}')
        .existsSync(), isTrue);
  });

  test('旧库已按同 SHA 导入但缺披风时，补挂披风而不是跳过', () async {
    final dir = await Directory.systemTemp.createTemp('builtin_cape_backfill_');
    addTearDown(() => dir.delete(recursive: true));

    final lib = SkinLibrary('${dir.path}${Platform.pathSeparator}skins');
    await lib.load();
    final list = await BuiltinSkinCatalog.load();
    final lancer = list.firstWhere((s) => s.file == 'crimson-lancer.png');

    // 模拟旧版本：同一张皮肤已入库，但当时清单没有 cape 字段。
    final old = await lib.importBytes(
      await BuiltinSkinCatalog.readPng(lancer),
      name: lancer.name,
      model: lancer.skinModel,
      source: 'builtin',
    );
    expect(old.capeFileName, isEmpty);

    final updated = await BuiltinSkinCatalog.importInto(lib, lancer);
    expect(updated.id, old.id);
    expect(updated.capeFileName, 'Crimson Lancer_cape.png');
    expect(
      File('${lib.rootDir}${Platform.pathSeparator}${updated.capeFileName}')
          .existsSync(),
      isTrue,
    );
    // 再导入一次不重复写文件、不产生副本。
    final again = await BuiltinSkinCatalog.importInto(lib, lancer);
    expect(again.capeFileName, updated.capeFileName);
    expect(lib.entries.length, 1);
  });

  test('内置皮肤可导入皮肤库且重复导入不产生副本', () async {
    final dir = await Directory.systemTemp.createTemp('builtin_skin_test_');
    addTearDown(() => dir.delete(recursive: true));

    final lib = SkinLibrary('${dir.path}${Platform.pathSeparator}skins');
    await lib.load();
    final list = await BuiltinSkinCatalog.load();
    final skin = list.firstWhere((s) => s.file == 'maple-hoodie.png');

    final first = await BuiltinSkinCatalog.importInto(lib, skin);
    expect(first.source, 'builtin');
    expect(first.model, SkinModel.classic);
    expect(lib.entries.length, 1);

    final again = await BuiltinSkinCatalog.importInto(lib, skin);
    expect(again.id, first.id);
    expect(lib.entries.length, 1);
  });
}
