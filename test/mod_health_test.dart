// Mod 健康诊断：重复 / 缺前置 / 版本不符 / 加载器不符 / 禁用项。
import 'package:mc_localizer_flutter/core/mod_health.dart';
import 'package:test/test.dart';

HealthMod mod(
  String id, {
  String name = '',
  bool enabled = true,
  String loader = 'Fabric',
  String path = '',
  String? fileName,
}) =>
    HealthMod(
      fileName: fileName ?? '$id.jar',
      path: path.isEmpty ? '/mods/$id.jar' : path,
      enabled: enabled,
      modId: id,
      modName: name.isEmpty ? id : name,
      loaderKind: loader,
    );

void main() {
  test('版本范围解析：通配 / 比较符 / Maven 区间 / 精确', () {
    expect(versionSatisfies('1.20.1', '1.20.x'), isTrue);
    expect(versionSatisfies('1.19.2', '1.20.x'), isFalse);
    expect(versionSatisfies('1.20.4', '>=1.20'), isTrue);
    expect(versionSatisfies('1.19.4', '>=1.20'), isFalse);
    expect(versionSatisfies('1.20.1', '[1.20,1.21)'), isTrue);
    expect(versionSatisfies('1.21.0', '[1.20,1.21)'), isFalse);
    expect(versionSatisfies('1.20', '*'), isTrue);
    expect(versionSatisfies('1.20.1', '1.20.1'), isTrue);
    expect(versionSatisfies('snapshot-xyz', '1.20.x'), isNull);
  });

  test('加载器兼容性判断', () {
    expect(loaderCompatible('Fabric', 'Fabric'), isTrue);
    expect(loaderCompatible('Fabric', 'Forge'), isFalse);
    expect(loaderCompatible('NeoForge', 'Forge'), isTrue); // 兼容层，交给警告
    expect(loaderCompatible('Forge', 'Fabric'), isFalse);
    expect(loaderCompatible('Fabric', '未知'), isNull);
  });

  test('全部健康时报告 healthy', () {
    final report = analyzeMods(
      [mod('jei', name: 'JEI'), mod('architectury')],
      mcVersion: '1.20.1',
      loader: 'Fabric',
      requirements: {
        '/mods/jei.jar': const ModRequirements(
          mcRange: '>=1.20',
          dependencies: {'architectury': '*'},
        ),
      },
    );
    expect(report.healthy, isTrue);
    expect(report.issues, isEmpty);
    expect(report.enabledMods, 2);
  });

  test('重复 modId 报严重错误', () {
    final report = analyzeMods(
      [mod('jei', name: 'JEI A'), mod('jei', name: 'JEI B', path: '/mods/jei2.jar')],
      mcVersion: '1.20.1',
      loader: 'Fabric',
    );
    expect(report.errors, 1);
    expect(report.issues.first.kind, ModIssueKind.duplicate);
    expect(report.issues.first.searchQuery, 'JEI A');
  });

  test('缺前置报严重错误，前置 modId 带搜索词', () {
    final report = analyzeMods(
      [mod('jei', name: 'JEI')],
      mcVersion: '1.20.1',
      loader: 'Fabric',
      requirements: {
        '/mods/jei.jar': const ModRequirements(dependencies: {'architectury': '>=9'}),
      },
    );
    expect(report.errors, 1);
    final issue = report.issues.single;
    expect(issue.kind, ModIssueKind.missingDependency);
    expect(issue.searchQuery, 'architectury');
    expect(issue.detail, contains('>=9'));
  });

  test('翻译后 modId 读不到时按文件名兜底，不误报缺前置', () {
    final report = analyzeMods(
      [
        mod('jei', name: 'JEI'),
        HealthMod(
          fileName: 'architectury_zh_cn.jar',
          path: '/mods/architectury_zh_cn.jar',
          enabled: true,
          modId: '', // 翻译重写后元数据读取失败
          modName: 'Architectury',
          loaderKind: 'Fabric',
        ),
      ],
      mcVersion: '1.20.1',
      loader: 'Fabric',
      requirements: {
        '/mods/jei.jar': const ModRequirements(
          dependencies: {'architectury': '>=9'},
        ),
      },
    );
    expect(
      report.issues.where((i) => i.kind == ModIssueKind.missingDependency),
      isEmpty,
    );
  });

  test('带版本号的汉化产物文件名也能兜底识别前置', () {
    final report = analyzeMods(
      [
        mod('jei', name: 'JEI'),
        HealthMod(
          fileName: 'fabric-api-0.91.0+1.20.1_zh_cn.jar',
          path: '/mods/fabric-api-0.91.0+1.20.1_zh_cn.jar',
          enabled: true,
          modId: '',
          modName: 'Fabric API',
          loaderKind: 'Fabric',
        ),
      ],
      mcVersion: '1.20.1',
      loader: 'Fabric',
      requirements: {
        '/mods/jei.jar': const ModRequirements(dependencies: {'fabric-api': '*'}),
      },
    );
    expect(
      report.issues.where((i) => i.kind == ModIssueKind.missingDependency),
      isEmpty,
    );
  });

  test('文件名兜底不会把 sodium-extra 误认成 sodium', () {
    final report = analyzeMods(
      [
        HealthMod(
          fileName: 'sodium-extra-1.20.1_zh_cn.jar',
          path: '/mods/sodium-extra-1.20.1_zh_cn.jar',
          enabled: true,
          modId: '',
          modName: 'Sodium Extra',
          loaderKind: 'Fabric',
        ),
      ],
      mcVersion: '1.20.1',
      loader: 'Fabric',
      requirements: {
        '/mods/sodium-extra-1.20.1_zh_cn.jar': const ModRequirements(
          dependencies: {'sodium': '*'},
        ),
      },
    );
    expect(
      report.issues.where((i) => i.kind == ModIssueKind.missingDependency),
      isNotEmpty,
    );
  });

  test('.disabled 的禁用 mod 不参与兜底，前置被禁用时照常报缺失', () {
    expect(modIdCandidatesFromFileName('architectury.jar.disabled'), isEmpty);
    expect(modIdCandidatesFromFileName('architectury.jar.disabled.2'), isEmpty);

    final report = analyzeMods(
      [
        mod('jei', name: 'JEI'),
        HealthMod(
          fileName: 'architectury.jar.disabled',
          path: '/mods/architectury.jar.disabled',
          enabled: false,
          modId: 'architectury',
          modName: 'Architectury',
          loaderKind: 'Fabric',
        ),
      ],
      mcVersion: '1.20.1',
      loader: 'Fabric',
      requirements: {
        '/mods/jei.jar': const ModRequirements(
          dependencies: {'architectury': '>=9'},
        ),
      },
    );
    expect(
      report.issues.where((i) => i.kind == ModIssueKind.missingDependency),
      isNotEmpty,
    );
  });

  test('平台自带依赖（minecraft/forge）不算缺前置', () {
    final report = analyzeMods(
      [mod('foo')],
      mcVersion: '1.20.1',
      loader: 'Forge',
      requirements: {
        '/mods/foo.jar': const ModRequirements(
          dependencies: {'minecraft': '1.20.1', 'forge': '*'},
        ),
      },
    );
    expect(report.issues.where((i) => i.kind == ModIssueKind.missingDependency), isEmpty);
  });

  test('版本不符与加载器不符分别报严重错误', () {
    final report = analyzeMods(
      [mod('foo', name: 'Foo', loader: 'Forge')],
      mcVersion: '1.20.1',
      loader: 'Fabric',
      requirements: {
        '/mods/foo.jar': const ModRequirements(mcRange: '1.19.2'),
      },
    );
    final kinds = report.issues.map((i) => i.kind).toSet();
    expect(kinds, contains(ModIssueKind.versionMismatch));
    expect(kinds, contains(ModIssueKind.loaderMismatch));
    expect(report.errors, 2);
  });

  test('NeoForge 实例中的 Forge mod 只报警告', () {
    final report = analyzeMods(
      [mod('foo', loader: 'Forge')],
      mcVersion: '1.20.1',
      loader: 'NeoForge',
    );
    expect(report.errors, 0);
    expect(report.warnings, 1);
  });

  test('禁用的 mod 汇总为一条提示', () {
    final report = analyzeMods(
      [mod('on'), mod('off', enabled: false)],
      mcVersion: '1.20.1',
      loader: 'Fabric',
    );
    expect(report.healthy, isTrue);
    final info = report.issues.where((i) => i.level == ModIssueLevel.info).toList();
    expect(info.length, 1);
    expect(info.first.title, contains('1 个'));
  });

  test('每条问题都带 mod 文件名（重复/版本/加载器/缺前置）', () {
    // 版本不符 + 加载器不符 + 缺前置都来自同一个 mod，文件名应逐条标明。
    final report = analyzeMods(
      [mod('foo', name: 'Foo', loader: 'Forge')],
      mcVersion: '1.20.1',
      loader: 'Fabric',
      requirements: {
        '/mods/foo.jar': ModRequirements(
          mcRange: '1.19.2',
          dependencies: const {'architectury': '>=9'},
        ),
      },
    );
    final actionable = report.issues
        .where((i) => i.kind != ModIssueKind.disabled)
        .toList();
    expect(actionable, isNotEmpty);
    for (final issue in actionable) {
      expect(issue.modFileName, 'foo.jar',
          reason: '${issue.kind} 应标注所属 mod 文件');
    }
  });

  test('重复安装标注全部冲突文件名', () {
    final report = analyzeMods(
      [
        mod('jei', name: 'JEI A', path: '/mods/jei-a.jar', fileName: 'jei-a.jar'),
        mod('jei', name: 'JEI B', path: '/mods/jei-b.jar', fileName: 'jei-b.jar'),
      ],
      mcVersion: '1.20.1',
      loader: 'Fabric',
    );
    final dup = report.issues.firstWhere((i) => i.kind == ModIssueKind.duplicate);
    expect(dup.modFileName, contains('jei-a.jar'));
    expect(dup.modFileName, contains('jei-b.jar'));
  });

  test('禁用项汇总不关联单个文件', () {
    final report = analyzeMods(
      [mod('on'), mod('off', enabled: false)],
      mcVersion: '1.20.1',
      loader: 'Fabric',
    );
    final info = report.issues.firstWhere((i) => i.kind == ModIssueKind.disabled);
    expect(info.modFileName, isEmpty);
  });
}
