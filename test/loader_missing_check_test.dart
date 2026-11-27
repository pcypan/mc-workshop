// 启动前加载器缺失体检的单测。
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/loader_missing_check.dart';
import 'package:test/test.dart';

InstanceInfo _inst({
  String loader = 'vanilla',
  String mcVersion = '26.1.1',
  int modsEnabled = 0,
  int modsDisabled = 0,
}) =>
    InstanceInfo(
      id: 'x',
      dir: '/tmp/x',
      jsonPath: '',
      mcVersion: mcVersion,
      loader: loader,
      loaderVersion: '',
      type: 'release',
      javaMajor: 21,
      hasClientJar: true,
      hasAssetIndex: true,
      missingLibraries: 0,
      totalLibraries: 0,
      modsEnabled: modsEnabled,
      modsDisabled: modsDisabled,
      sizeBytes: 0,
      lastModified: null,
      isolatedMods: false,
    );

void main() {
  group('detectLoaderMissing', () {
    test('原版 + 有启用 mod → 报缺失', () {
      final issue = detectLoaderMissing(_inst(modsEnabled: 26));
      expect(issue, isNotNull);
      expect(issue!.reason, contains('原版 26.1.1'));
      expect(issue.reason, contains('26 个 mod'));
      expect(issue.advice, contains('一键'));
      expect(issue.advice, contains('加载器'));
    });

    test('原版 + 只有禁用 mod → 不报', () {
      expect(detectLoaderMissing(_inst(modsEnabled: 0, modsDisabled: 17)), isNull);
    });

    test('原版 + 无 mod → 不报', () {
      expect(detectLoaderMissing(_inst()), isNull);
    });

    test('已装 Fabric/NeoForge/Forge/Quilt → 一律不报缺失', () {
      for (final loader in ['Fabric', 'NeoForge', 'Forge', 'Quilt']) {
        expect(
          detectLoaderMissing(_inst(loader: loader, modsEnabled: 10)),
          isNull,
          reason: '$loader 已识别，不应误报缺失',
        );
      }
    });

    test('OptiFine + 有 mod → 报（加载器不符）', () {
      final issue = detectLoaderMissing(_inst(loader: 'OptiFine', modsEnabled: 3));
      expect(issue, isNotNull);
      expect(issue!.reason, contains('OptiFine 26.1.1'));
    });

    test('未知加载器 + 有 mod → 报', () {
      expect(
        detectLoaderMissing(_inst(loader: 'unknown', modsEnabled: 2)),
        isNotNull,
      );
    });

    test('提示包含被禁用 mod 数量', () {
      final issue = detectLoaderMissing(
        _inst(modsEnabled: 3, modsDisabled: 5),
      );
      expect(issue!.reason, contains('3 个已启用'));
      expect(issue.reason, contains('5 个被禁用'));
    });
  });

  group('suggestLoaders', () {
    test('按 mod 类型统计数量与示例名', () {
      final s = suggestLoaders([
        const ModLoaderHint('Fabric', '钠 Sodium'),
        const ModLoaderHint('fabric', 'Iris'),
        const ModLoaderHint('Forge', 'JEI'),
      ]);
      expect(s.length, 2);
      expect(s.first.kind, ModLoaderKind.fabric);
      expect(s.first.count, 2);
      expect(s.first.examples, ['钠 Sodium', 'Iris']);
      expect(s[1].kind, ModLoaderKind.forge);
      expect(s[1].count, 1);
    });

    test('未知 loaderKind 被忽略，避免无证据的一键安装', () {
      expect(
        suggestLoaders([
          const ModLoaderHint('未知', 'a'),
          const ModLoaderHint('', 'b'),
        ]),
        isEmpty,
      );
    });

    test('数量相同时 Fabric > NeoForge > Forge > Quilt', () {
      final s = suggestLoaders([
        const ModLoaderHint('Quilt', 'q'),
        const ModLoaderHint('Forge', 'f'),
        const ModLoaderHint('NeoForge', 'n'),
        const ModLoaderHint('Fabric', 'b'),
      ]);
      expect(
        s.map((e) => e.kind).toList(),
        [
          ModLoaderKind.fabric,
          ModLoaderKind.neoForge,
          ModLoaderKind.forge,
          ModLoaderKind.quilt,
        ],
      );
    });

    test('示例名最多取三个', () {
      final s = suggestLoaders([
        for (var i = 0; i < 6; i++)
          ModLoaderHint('Fabric', 'mod$i'),
      ]);
      expect(s.single.count, 6);
      expect(s.single.examples, ['mod0', 'mod1', 'mod2']);
    });
  });
}
