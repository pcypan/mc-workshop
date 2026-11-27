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
      expect(issue.advice, contains('Fabric'));
      expect(issue.advice, contains('NeoForge'));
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
}
