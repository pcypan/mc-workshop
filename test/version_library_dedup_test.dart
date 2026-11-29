/// 版本库去重回归测试：同 name 的「主 jar 条目」与「natives 条目」不能被互相覆盖。
///
/// 背景（等价无尽机械 Forge 1.18.2 实机崩溃）：
/// 扁平 version json 里 lwjgl 拆成两条记录——一条主 jar（无 natives 字段），
/// 一条 natives（带 natives 字段），两者 name 同为 org.lwjgl:lwjgl:3.2.2，
/// classifier 都为 null。旧 key = group:artifact:classifier 把它们判为同一个，
/// 后出现的 natives 条目覆盖主 jar 条目 → classpath 丢失 lwjgl 主 jar →
/// Mixin 解析类元数据时找不到 org.lwjgl.system.MemoryUtil，启动 14 秒后崩溃。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/version_meta.dart';

late Directory _tmp;
late String _versions;

void _writeVersion(String id, List<Map<String, dynamic>> libraries) {
  final dir = Directory('$_versions${Platform.pathSeparator}$id');
  dir.createSync(recursive: true);
  File('${dir.path}${Platform.pathSeparator}$id.json').writeAsStringSync(
    jsonEncode({'id': id, 'libraries': libraries}),
  );
}

Map<String, dynamic> _mainJar(String name) => {
      'name': name,
      'downloads': {
        'artifact': {
          'path': '${name.replaceAll(':', '/')}/${name.split(':').last}.jar',
        },
      },
    };

/// 扁平 natives 条目：与主 jar 同 name，但带 natives 字段 + classifiers。
Map<String, dynamic> _nativeEntry(String name) => {
      'name': name,
      'downloads': {
        'artifact': {
          'path': '${name.replaceAll(':', '/')}/${name.split(':').last}.jar',
        },
        'classifiers': {
          'natives-windows': {
            'path': '${name.replaceAll(':', '/')}/${name.split(':').last}-natives-windows.jar',
          },
        },
      },
      'natives': {'windows': 'natives-windows'},
    };

void main() {
  setUp(() {
    _tmp = Directory.systemTemp.createTempSync('lib_dedup_test_');
    _versions = '${_tmp.path}${Platform.pathSeparator}versions';
    Directory(_versions).createSync(recursive: true);
  });

  tearDown(() {
    if (_tmp.existsSync()) _tmp.deleteSync(recursive: true);
  });

  test('同 name 的主 jar 与 natives 条目都保留（还原 lwjgl 扁平结构）', () {
    _writeVersion('flat', [
      _mainJar('org.lwjgl:lwjgl:3.2.2'),
      _nativeEntry('org.lwjgl:lwjgl:3.2.2'),
    ]);
    final warnings = <String>[];
    final meta = VersionMeta.load(_versions, 'flat', warnings: warnings);

    expect(warnings, isEmpty);
    // 关键断言：两条都要在，natives 不能顶掉主 jar。
    final lwjgl = meta.libraries.where((l) => l.name == 'org.lwjgl:lwjgl:3.2.2').toList();
    expect(lwjgl.length, 2,
        reason: '主 jar 条目与 natives 条目都必须保留，否则 classpath 会丢 lwjgl 主 jar');
    expect(lwjgl.any((l) => l.isNativeArchive), isTrue, reason: 'natives 条目要在');
    expect(lwjgl.any((l) => !l.isNativeArchive && l.relativePath != null), isTrue,
        reason: '主 jar 条目要在，且能给出 classpath 路径');
  });

  test('真正重复的同一条目仍被去重（保持 NeoForge 不 Duplicate key）', () {
    _writeVersion('dup', [
      _mainJar('com.foo:bar:1.0'),
      _mainJar('com.foo:bar:1.0'),
      _mainJar('com.foo:bar:1.0'),
    ]);
    final meta = VersionMeta.load(_versions, 'dup', warnings: <String>[]);
    expect(meta.libraries.where((l) => l.name == 'com.foo:bar:1.0').length, 1);
  });

  test('父子版本同键覆盖仍生效（子版本新版本覆盖父版本）', () {
    _writeVersion('parent', [_mainJar('com.shared:lib:1.0')]);
    final childDir = Directory('$_versions${Platform.pathSeparator}child');
    childDir.createSync(recursive: true);
    File('${childDir.path}${Platform.pathSeparator}child.json').writeAsStringSync(
      jsonEncode({
        'id': 'child',
        'inheritsFrom': 'parent',
        'libraries': [_mainJar('com.shared:lib:2.0')],
      }),
    );
    // 用 mergeWithParent 的路径：load(child) 会自动合并 parent。
    final meta = VersionMeta.load(_versions, 'child', warnings: <String>[]);
    final shared = meta.libraries.where((l) => l.artifactName == 'lib').toList();
    expect(shared.length, 1, reason: '父子同键只留一条');
    expect(shared.single.version, '2.0', reason: '子版本覆盖父版本');
  });
}
