// Jar-in-Jar 内嵌依赖解析：避免把 JiJ 打包的前置误报成「缺少前置」。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:mc_localizer_flutter/core/mod_health.dart';
import 'package:test/test.dart';

String _fabricMod(String id, {Map<String, String> depends = const {}}) {
  final deps = <String, dynamic>{'minecraft': '>=1.20'};
  deps.addAll(depends);
  return jsonEncode({'id': id, 'name': id, 'depends': deps});
}

/// 造一个内嵌 jar 的字节。
List<int> _innerJar(String id, {Map<String, String> depends = const {}}) {
  final a = Archive();
  final bytes = utf8.encode(_fabricMod(id, depends: depends));
  a.addFile(ArchiveFile('fabric.mod.json', bytes.length, bytes));
  return ZipEncoder().encode(a)!;
}

/// 造一个主 jar（可含若干 JiJ 内嵌 jar）。
String _writeJar(String dir, String name, String mainJson, List<List<int>> inners) {
  final a = Archive();
  final mainBytes = utf8.encode(mainJson);
  a.addFile(ArchiveFile('fabric.mod.json', mainBytes.length, mainBytes));
  for (var i = 0; i < inners.length; i++) {
    a.addFile(ArchiveFile('META-INF/jars/inner$i.jar', inners[i].length, inners[i]));
  }
  final path = '$dir${Platform.pathSeparator}$name';
  File(path).writeAsBytesSync(ZipEncoder().encode(a)!);
  return path;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('jij_test_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  test('readModRequirements 解析 JiJ 内嵌 mod 的 id', () {
    final path = _writeJar(
      tmp.path,
      'main.jar',
      _fabricMod('mainmod', depends: {'somelib': '*'}),
      [_innerJar('embeddedlib')],
    );
    final req = readModRequirements(path);
    expect(req.dependencies['somelib'], '*');
    expect(req.embeddedIds, contains('embeddedlib'));
    expect(req.embeddedDependencies, isEmpty);
  });

  test('JiJ 内嵌 mod 的第三方依赖被合并进外部依赖', () {
    final path = _writeJar(
      tmp.path,
      'main.jar',
      _fabricMod('mainmod'),
      [_innerJar('embeddedlib', depends: {'thirdpartylib': '>=2'})],
    );
    final req = readModRequirements(path);
    expect(req.embeddedIds, contains('embeddedlib'));
    expect(req.embeddedDependencies['thirdpartylib'], '>=2');
  });

  test('体检不把 JiJ 内嵌前置误报成缺前置', () {
    final path = _writeJar(
      tmp.path,
      'mainmod.jar',
      _fabricMod('mainmod', depends: {'embeddedlib': '*'}),
      [_innerJar('embeddedlib')],
    );
    final req = readModRequirements(path);
    final report = analyzeMods(
      [
        HealthMod(
          fileName: 'mainmod.jar',
          path: path,
          enabled: true,
          modId: 'mainmod',
          modName: 'Main Mod',
          loaderKind: 'Fabric',
        ),
      ],
      mcVersion: '1.20.1',
      loader: 'Fabric',
      requirements: {path: req},
    );
    expect(
      report.issues.where((i) => i.kind == ModIssueKind.missingDependency),
      isEmpty,
      reason: 'embeddedlib 随 JiJ 打包，不应报缺前置',
    );
  });

  test('体检仍能报出JiJ内嵌mod真正缺失的第三方依赖', () {
    final path = _writeJar(
      tmp.path,
      'mainmod.jar',
      _fabricMod('mainmod'),
      [_innerJar('embeddedlib', depends: {'thirdpartylib': '>=2'})],
    );
    final req = readModRequirements(path);
    final report = analyzeMods(
      [
        HealthMod(
          fileName: 'mainmod.jar',
          path: path,
          enabled: true,
          modId: 'mainmod',
          modName: 'Main Mod',
          loaderKind: 'Fabric',
        ),
      ],
      mcVersion: '1.20.1',
      loader: 'Fabric',
      requirements: {path: req},
    );
    final missing = report.issues
        .where((i) => i.kind == ModIssueKind.missingDependency)
        .toList();
    expect(missing, hasLength(1));
    expect(missing.single.searchQuery, 'thirdpartylib');
  });

  test('损坏的内嵌 jar 不影响主 jar 的依赖读取', () {
    final a = Archive();
    final mainBytes = utf8.encode(_fabricMod('mainmod', depends: {'lib': '*'}));
    a.addFile(ArchiveFile('fabric.mod.json', mainBytes.length, mainBytes));
    a.addFile(ArchiveFile('META-INF/jars/broken.jar', 5, utf8.encode('xxxxx')));
    final path = '${tmp.path}${Platform.pathSeparator}main.jar';
    File(path).writeAsBytesSync(ZipEncoder().encode(a)!);

    final req = readModRequirements(path);
    expect(req.dependencies['lib'], '*');
  });

  test('Forge mods.toml：[[mods]] 自身 modId 不被当成依赖（无自环）', () {
    final toml = '''
modLoader = "javafml"
loaderVersion = "[47,)"

[[mods]]
modId = "mymod"
version = "1.0.0"
displayName = "My Mod"

[[dependencies.mymod]]
modId = "minecraft"
mandatory = true
versionRange = "[1.20,1.21)"

[[dependencies.mymod]]
modId = "somelib"
mandatory = true
versionRange = "[2.0,)"
''';
    final a = Archive();
    final tomlBytes = utf8.encode(toml);
    a.addFile(ArchiveFile('META-INF/mods.toml', tomlBytes.length, tomlBytes));
    final path = '${tmp.path}${Platform.pathSeparator}forge.jar';
    File(path).writeAsBytesSync(ZipEncoder().encode(a)!);

    final req = readModRequirements(path);
    expect(req.dependencies.containsKey('mymod'), isFalse,
        reason: '[[mods]] 自身 id 不应成为依赖，否则依赖图出现自环');
    expect(req.dependencies['somelib'], '[2.0,)');
    expect(req.mcRange, '[1.20,1.21)');

    final graph = buildDependencyGraph(
      [
        HealthMod(
          fileName: 'forge.jar',
          path: path,
          enabled: true,
          modId: 'mymod',
          modName: 'My Mod',
          loaderKind: 'Forge',
        ),
      ],
      requirements: {path: req},
    );
    final node = graph.nodes.firstWhere((n) => n.id == 'mymod');
    expect(node.dependedBy, isEmpty, reason: '不应出现「被依赖：自己」');
  });
}
