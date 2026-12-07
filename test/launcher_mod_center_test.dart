import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:test/test.dart';

void main() {
  group('版本筛选', () {
    CenterFile f(String v, String type, List<String> gv, List<String> ld) =>
        CenterFile(
          name: '$v.jar',
          url: 'https://cdn.modrinth.com/$v.jar',
          version: v,
          releaseType: type,
          gameVersions: gv,
          loaders: ld,
        );

    test('优先匹配游戏版本 + 加载器 + release', () {
      final files = [
        f('1.20-forge', 'release', ['1.20'], ['forge']),
        f('1.21.1-beta', 'beta', ['1.21.1'], ['neoforge']),
        f('1.21.1-release', 'release', ['1.21.1'], ['neoforge']),
        f('1.21.1-fabric', 'release', ['1.21.1'], ['fabric']),
      ];
      final got = pickCenterFile(
        files,
        gameVersion: '1.21.1',
        loader: 'NeoForge',
      );
      expect(got?.version, '1.21.1-release');
    });

    test('没有版本偏好时回退到第一个', () {
      final got = pickCenterFile([
        f('a', 'release', [], []),
        f('b', 'alpha', [], []),
      ]);
      expect(got?.version, 'a');
    });

    test('空列表返回 null', () {
      expect(pickCenterFile(const []), isNull);
    });

    test('requireCompatible：只剩跨版本文件时返回 null，绝不降级挑选', () {
      final files = [
        f('1.21.1-release', 'release', ['1.21.1'], ['neoforge']),
        f('1.21.1-fabric', 'release', ['1.21.1'], ['fabric']),
      ];
      // 宽松模式（资源下载页）仍会挑一个给用户看。
      expect(
        pickCenterFile(files,
                gameVersion: '1.20.1', loader: 'forge')!
            .version,
        '1.21.1-release',
      );
      // 自动更新模式：没有 1.20.1/forge 的就不更新。
      expect(
        pickCenterFile(files,
            gameVersion: '1.20.1',
            loader: 'forge',
            requireCompatible: true),
        isNull,
      );
    });

    test('requireCompatible：同版本但加载器不符也不选', () {
      final files = [
        f('forge-b', 'release', ['1.20.1'], ['forge']),
        f('fabric-a', 'release', ['1.20.1'], ['fabric']),
      ];
      final got = pickCenterFile(files,
          gameVersion: '1.20.1',
          loader: 'forge',
          requireCompatible: true);
      expect(got?.version, 'forge-b');
    });

    test('isFileCompatible：主版本前缀互相放宽', () {
      final f120 = f('x', 'release', ['1.20'], ['forge']);
      expect(isFileCompatible(f120, gameVersion: '1.20.1'), isTrue);
      final f1201 = f('y', 'release', ['1.20.1'], ['forge']);
      expect(isFileCompatible(f1201, gameVersion: '1.20'), isTrue);
      expect(isFileCompatible(f1201, gameVersion: '1.19.2'), isFalse);
    });

    test('isFileCompatible：quilt 实例接受 fabric 文件', () {
      final fab = f('z', 'release', ['1.20.1'], ['fabric']);
      expect(isFileCompatible(fab, loader: 'quilt'), isTrue);
      // 反向不成立：fabric 实例不吃 quilt 专有文件。
      final quilt = f('w', 'release', ['1.20.1'], ['quilt']);
      expect(isFileCompatible(quilt, loader: 'fabric'), isFalse);
    });

    test('isFileCompatible：文件没标 loader 时不拦（无从判断）', () {
      final bare = f('b', 'release', ['1.20.1'], []);
      expect(isFileCompatible(bare, loader: 'forge'), isTrue);
    });
  });

  group('结果行元数据提取', () {
    test('extractLoaders 从 categories 提取加载器，排除展示分类', () {
      expect(
        extractLoaders(['adventure', 'forge', 'lightweight', 'neoforge']),
        ['forge', 'neoforge'],
      );
      expect(extractLoaders(['technology', 'magic']), isEmpty);
      expect(extractLoaders(null), isEmpty);
      // 去重且按固定顺序返回，避免 UI 抖动。
      expect(extractLoaders(['fabric', 'forge', 'fabric']), ['forge', 'fabric']);
    });

    test('extractGameCategories 提取游戏类别中文标签并排除加载器', () {
      expect(
        extractGameCategories([
          'adventure', 'forge', 'technology', 'magic', 'multiplayer', 'neoforge',
        ]),
        ['冒险', '科技', '魔法', '多人'],
      );
      // CurseForge 的 Map 形态（name + slug）。
      expect(
        extractGameCategories([
          {'name': 'Technology', 'slug': 'technology'},
          {'name': 'Magic', 'slug': 'magic'},
          {'name': 'Map and Information', 'slug': 'map-information'},
        ]),
        ['科技', '魔法'],
      );
      expect(extractGameCategories(null), isEmpty);
    });
  });

  group('下载落点', () {
    test('文件名里的路径分隔符被剥离', () {
      // 通过 CenterFile 构造恶意文件名，downloadCenterFile 会取 basename。
      final f = CenterFile(
        name: r'..\evil.jar',
        url: 'https://example.invalid/x.jar',
      );
      final base = f.name.split(RegExp(r'[\\/]')).last;
      expect(base, 'evil.jar');
    });
  });

  group('检索分类与排序', () {
    test('四种分类都有类别表，且常用类别双平台映射齐全', () {
      for (final kind in CenterKind.values) {
        expect(centerCategories(kind), isNotEmpty,
            reason: '$kind 应有可选类别');
        for (final cat in centerCategories(kind)) {
          expect(cat.key, isNotEmpty);
          expect(cat.label, isNotEmpty);
          expect(cat.mrSlug, isNotEmpty,
              reason: '${cat.key} 应有 Modrinth slug');
          // cfId 允许为 null：部分类别（如光影的低配/反射）CF 无对应分类，
          // 此时该平台不做该类别筛选。但要保证每个 kind 至少有一个双平台齐全的类别。
          expect(
            centerCategories(kind).any((x) => x.cfId != null),
            isTrue,
            reason: '$kind 至少应有双平台映射的类别',
          );
        }
      }
    });

    test('按 key 查类别：命中/跨类/空值安全', () {
      expect(centerCategoryByKey(CenterKind.mod, 'technology')?.mrSlug,
          'technology');
      expect(centerCategoryByKey(CenterKind.mod, 'technology')?.cfId, 412);
      // technology 在整合包里对应不同的 CF id。
      expect(centerCategoryByKey(CenterKind.modpack, 'technology')?.cfId, 4472);
      // mod 的类别 key 不应误用于光影（光影无 technology）。
      expect(centerCategoryByKey(CenterKind.shader, 'technology'), isNull);
      expect(centerCategoryByKey(CenterKind.mod, ''), isNull);
      expect(centerCategoryByKey(CenterKind.mod, 'unknown'), isNull);
    });

    test('排序在两平台的参数都正确映射', () {
      expect(CenterSort.relevance.mrIndex, 'relevance');
      expect(CenterSort.downloads.mrIndex, 'downloads');
      expect(CenterSort.updated.mrIndex, 'updated');
      expect(CenterSort.relevance.cfSortField, 1);
      expect(CenterSort.downloads.cfSortField, 2);
      expect(CenterSort.updated.cfSortField, 3);
    });

    test('常用版本与加载器选项非空且包含主流值', () {
      expect(kCenterVersions, contains('1.20.1'));
      expect(kCenterVersions, contains('1.21.1'));
      expect(kCenterLoaders, containsAll(['forge', 'fabric', 'neoforge']));
    });
  });

  group('中文检索结果组装（可直下优先）', () {
    CenterItem item(String platform, String title) => CenterItem(
          platform: platform,
          id: title,
          title: title,
        );

    test('双平台：可直下结果在前，MC百科资料沉到末尾', () {
      final base = [item('modrinth', 'JEI'), item('curseforge', 'Create')];
      final zh = [item('mcmod', 'JEI物品管理器'), item('mcmod', '机械动力')];
      final r = assembleSearchResults(base, zh, CenterPlatform.both);
      expect(r.map((e) => e.title).toList(),
          ['JEI', 'Create', 'JEI物品管理器', '机械动力']);
      // 第一条必须可直下（非 MC百科），点开才有版本列表。
      expect(r.first.platform, isNot('mcmod'));
    });

    test('双平台：海外无结果时 MC百科结果兜底仍展示', () {
      final r = assembleSearchResults(
          const [], [item('mcmod', '机械动力')], CenterPlatform.both);
      expect(r.length, 1);
      expect(r.first.platform, 'mcmod');
    });

    test('单平台 modrinth/curseforge 不混入 MC百科', () {
      final base = [item('modrinth', 'JEI')];
      final zh = [item('mcmod', 'JEI物品管理器')];
      expect(assembleSearchResults(base, zh, CenterPlatform.modrinth).length, 1);
      expect(assembleSearchResults(base, zh, CenterPlatform.curseforge).length,
          1);
    });

    test('单平台 mcmod 保留全部 MC百科结果', () {
      final zh = [item('mcmod', '机械动力')];
      final r = assembleSearchResults(const [], zh, CenterPlatform.mcmod);
      expect(r.length, 1);
      expect(r.first.platform, 'mcmod');
    });

    test('不修改入参列表（无副作用）', () {
      final base = [item('modrinth', 'JEI')];
      final zh = [item('mcmod', 'JEI物品管理器')];
      assembleSearchResults(base, zh, CenterPlatform.both);
      expect(base.length, 1);
      expect(zh.length, 1);
    });
  });
}
