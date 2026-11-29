// 模组关系页数据层：依赖图构建（纯 Dart）。
import 'package:mc_localizer_flutter/core/mod_health.dart';
import 'package:test/test.dart';

HealthMod m(String id, {bool enabled = true}) => HealthMod(
      fileName: '$id.jar',
      path: '/mods/$id.jar',
      enabled: enabled,
      modId: id,
      modName: id,
      loaderKind: 'Fabric',
    );

void main() {
  test('构建依赖图：正向依赖 + 反向依赖', () {
    final graph = buildDependencyGraph(
      [m('architectury'), m('jei')],
      requirements: {
        '/mods/jei.jar': const ModRequirements(dependencies: {'architectury': '>=9'}),
      },
    );
    final jei = graph.nodes.firstWhere((n) => n.id == 'jei');
    final arch = graph.nodes.firstWhere((n) => n.id == 'architectury');
    expect(jei.dependencies['architectury'], '>=9');
    expect(jei.missingDependencies, isEmpty);
    expect(arch.dependedBy, contains('jei'));
    expect(graph.uninstalledDependencies, isEmpty);
  });

  test('未安装的前置进入 uninstalledDependencies', () {
    final graph = buildDependencyGraph(
      [m('jei')],
      requirements: {
        '/mods/jei.jar': const ModRequirements(dependencies: {'architectury': '>=9'}),
      },
    );
    final jei = graph.nodes.single;
    expect(jei.missingDependencies, contains('architectury'));
    expect(graph.uninstalledDependencies['architectury'], contains('jei'));
  });

  test('JiJ 内嵌前置不算未安装', () {
    final graph = buildDependencyGraph(
      [m('mainmod')],
      requirements: {
        '/mods/mainmod.jar': ModRequirements(
          dependencies: const {'embeddedlib': '*'},
          embeddedIds: const {'embeddedlib'},
        ),
      },
    );
    expect(graph.nodes.single.missingDependencies, isEmpty);
    expect(graph.uninstalledDependencies, isEmpty);
  });

  test('平台自带依赖不算缺失', () {
    final graph = buildDependencyGraph(
      [m('foo')],
      requirements: {
        '/mods/foo.jar': const ModRequirements(
          dependencies: {'minecraft': '*', 'fabric': '*'},
        ),
      },
    );
    expect(graph.nodes.single.missingDependencies, isEmpty);
  });

  test('节点按显示名排序', () {
    final graph = buildDependencyGraph([m('zeta'), m('alpha')]);
    expect(graph.nodes.map((n) => n.id).toList(), ['alpha', 'zeta']);
  });
}
