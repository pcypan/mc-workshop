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

    // 清单规模：100 张自研原创（8 分类）+ 100 张 NameMC 社区热门 = 200。
    // 这里断言具体数字是有意的：清单和 assets 目录必须严格同步，
    // 一旦有人只删 PNG 不重跑 tools/build_skin_manifest.py，这条就会挂。
    expect(list.length, 200);

    // 自研 100 张 + 社区热门 100 张（社区热门来自 NameMC 全时热搜榜抓取，
    // 条目由 tools/community_picks.json 提供，不做任何重绘）。
    final selfMade = list.where((s) => s.source == 'MC 汉化启动器').toList();
    final community = list.where((s) => s.source == 'NameMC').toList();
    expect(selfMade.length, 100);
    expect(community.length, 100);
    expect(community.every((s) => s.category == 'community-picks'), isTrue);
    expect(list.any((s) => s.source == 'MC Seed Maps'), isFalse);

    // 经典 / 纤细两种模型都要有，且 model 字段能被正确解析。
    expect(
      list.firstWhere((s) => s.file == 'astro-boy-frame.png').skinModel,
      SkinModel.slim,
    );
    expect(
      list.firstWhere((s) => s.file == 'verdant-bladebearer.png').skinModel,
      SkinModel.classic,
    );

    // 奥特曼四款（canonical 模板）必须在清单里。
    for (final file in const [
      'ultraman-tiga.png',
      'ultraman-zero.png',
      'ultraman-taro.png',
      'ultraman-classic.png',
    ]) {
      expect(list.any((s) => s.file == file), isTrue, reason: file);
    }

    // 自研八分类的分布（披风优先保留，无披风按分类配额取优，共 100 张）。
    expect(selfMade.where((s) => s.category == 'casual-and-cozy').length, 7);
    expect(
      selfMade.where((s) => s.category == 'explorers-and-adventurers').length,
      7,
    );
    expect(selfMade.where((s) => s.category == 'knights-and-warriors').length, 16);
    expect(selfMade.where((s) => s.category == 'sci-fi-and-tech').length, 14);
    expect(selfMade.where((s) => s.category == 'manga-legends').length, 17);
    expect(selfMade.where((s) => s.category == 'super-heroes').length, 17);
    expect(selfMade.where((s) => s.category == 'game-protagonists').length, 14);
    expect(selfMade.where((s) => s.category == 'animation-classics').length, 8);

    // 每个条目的 PNG 必须真实存在（缺文件是启动期最严重的错误）。
    for (final s in list) {
      final f = File('assets/builtin_skins/${s.file}');
      expect(f.existsSync(), isTrue, reason: '缺 PNG: ${s.file}');
      // 注意判空要用 s.cape（cape 无披风时为空串），不能用 capeAssetPath
      // ——后者带 'assets/builtin_skins/' 前缀，永远不会是空串。
      if (s.cape.isNotEmpty) {
        expect(File('assets/builtin_skins/${s.cape}').existsSync(), isTrue,
            reason: '缺披风 PNG: ${s.cape}');
      }
    }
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
    final skin = list.firstWhere((s) => s.file == 'crimson-lancer.png');

    final first = await BuiltinSkinCatalog.importInto(lib, skin);
    expect(first.source, 'builtin');
    expect(first.model, SkinModel.classic);
    expect(lib.entries.length, 1);

    final again = await BuiltinSkinCatalog.importInto(lib, skin);
    expect(again.id, first.id);
    expect(lib.entries.length, 1);
  });
}
