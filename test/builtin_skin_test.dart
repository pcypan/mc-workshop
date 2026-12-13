import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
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

    // 清单规模：96 自研原创（三份旧配方）+ 4 奥特曼 + 100 替换皮肤
    // + 50 日常题材 = 250。
    //
    // 这里断言具体数字是有意的：清单和 assets 目录必须严格同步，
    // 一旦有人只删 PNG 不重跑 tools/build_skin_manifest.py，这条就会挂。
    // 2026-12-12 之前是 200（含 100 张 NameMC 社区热门），那批已按版权考量
    // 整体删除，改由 100 张自研替换皮肤 + 50 张日常题材补位。
    expect(list.length, 250);

    // 全部为自研，不再有外部来源。
    final selfMade = list.where((s) => s.source == 'MC 汉化启动器').toList();
    expect(selfMade.length, 250);
    // NameMC 来源必须彻底消失：这是删干净的反向守卫，
    // 万一有人把 community_picks.json 放回去，这条会立刻报。
    expect(list.any((s) => s.source == 'NameMC'), isFalse);
    expect(list.any((s) => s.category == 'community-picks'), isFalse);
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

    // 八分类的分布（96 旧配方 + 4 奥特曼 + 100 替换 + 50 日常的合计）。
    //
    // casual-and-cozy 从 7 涨到 64：50 条日常题材按题材分了 10 个子类
    // （街头/校园/工装/田园/舞台……），由 build_skin_manifest.py 的
    // CATEGORY_ALIAS 统一归并到「日常休闲」。不给 UI 加 10 个标签的原因是
    // 这 10 类本质都在日常之下，筛选项从 8 个变成 17 个只会更难找。
    //
    // 未知分类必须为零：`_builtinCategoryLabel` 用 switch 的 `_ => cat`
    // 兜底，漏归并的英文串会直接显示给用户。
    const expectedCategories = <String, int>{
      'animation-classics': 16,
      'casual-and-cozy': 64,
      'explorers-and-adventurers': 14,
      'game-protagonists': 28,
      'knights-and-warriors': 32,
      'manga-legends': 34,
      'sci-fi-and-tech': 28,
      'super-heroes': 34,
    };
    for (final entry in expectedCategories.entries) {
      expect(
        list.where((s) => s.category == entry.key).length,
        entry.value,
        reason: entry.key,
      );
    }
    final unknown = list
        .map((s) => s.category)
        .where((c) => !expectedCategories.containsKey(c))
        .toSet();
    expect(unknown, isEmpty, reason: '未知分类会直接以英文串显示给用户');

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

  test('披风规范化：启用披风的配方一律升到 emblem，不会「没加载」', () {
    // 回归守卫：`border` / `plain` 配空徽记在 64×32 披风上只画一条边或一片纯色，
    // 进游戏读作「披风没加载」。生产链路（normalizeRenderFields）与重绘脚本
    // （render_builtin_recipes）都走 normalizeCapeFields，这里把规则钉住。
    //
    // 2026-12-13 实测背景：43 张旧披风已经靠这个规则修好过，但重绘脚本当时
    // 绕过了规范化，再用它重绘会把那批退回 border/plain —— 缺陷会静默回归。
    final borderCape = <String, dynamic>{
      'enabled': true,
      'style': 'border',
      'emblem': 'none',
    };
    normalizeCapeFields(borderCape);
    expect(borderCape['style'], 'emblem');
    // emblem 为空/无效时要用兜底色，否则徽记画不出来，视觉上仍然像没加载。
    expect(borderCape['emblem'], 'glow');

    final plainCape = <String, dynamic>{
      'enabled': true,
      'style': 'plain',
      'emblem': 'none',
    };
    normalizeCapeFields(plainCape);
    expect(plainCape['style'], 'emblem');
    expect(plainCape['emblem'], 'glow');

    // 已给有效徽记色的，保留原色而不是被兜底色覆盖。
    final goodCape = <String, dynamic>{
      'enabled': true,
      'style': 'border',
      'emblem': 'trim',
    };
    normalizeCapeFields(goodCape, resolvable: (_) => true);
    expect(goodCape['style'], 'emblem');
    expect(goodCape['emblem'], 'trim');

    // 未启用披风的不动 —— 别把「用户故意不要披风」改掉。
    final offCape = <String, dynamic>{
      'enabled': false,
      'style': 'plain',
      'emblem': 'none',
    };
    normalizeCapeFields(offCape);
    expect(offCape['style'], 'plain');
    expect(offCape['emblem'], 'none');
  });

  test('内置 88 张披风的配方经规范化后全部是 emblem', () {
    // 守住存量数据本身：不是只靠逻辑正确，而是五份配方里每一条启用披风的
    // 条目，走一遍 normalizeCapeFields 之后都必须是 emblem。
    //
    // 为什么读配方而不是读 PNG：成品图是位图，看不出 style 字段；而「会不会
    // 读作没加载」完全由 style 决定。配方才是这个缺陷的真实来源。
    const files = [
      'tools/builtin_recipes.json',
      'tools/demo_recipes.json',
      'tools/character_recipes.json',
      'tools/replacement_recipes.json',
      'tools/daily_recipes.json',
    ];
    var capeCount = 0;
    final bad = <String>[];
    for (final f in files) {
      final list =
          jsonDecode(File(f).readAsStringSync()) as List<dynamic>;
      for (final e in list) {
        final m = e as Map<String, dynamic>;
        final raw = (m['recipe'] as Map).cast<String, dynamic>();
        final cape = (raw['cape'] as Map?)?.cast<String, dynamic>() ??
            <String, dynamic>{};
        if (cape['enabled'] != true) continue;
        capeCount++;
        normalizeCapeFields(cape);
        if (cape['style'] != 'emblem') {
          bad.add('${m['file']}(style=${cape['style']})');
        }
        final em = cape['emblem'];
        if (em is! String || em.isEmpty || em == 'none') {
          bad.add('${m['file']}(emblem=$em)');
        }
      }
    }
    expect(capeCount, 88);
    expect(bad, isEmpty,
        reason: '这些披风规范化后仍不是 emblem，进游戏会读作没加载');
  });
}
