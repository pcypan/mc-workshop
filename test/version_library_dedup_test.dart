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
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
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

  test('父子版本不同版本各自保留、同版本才覆盖', () {
    _writeVersion('parent', [_mainJar('com.shared:lib:1.0')]);
    final childDir = Directory('$_versions${Platform.pathSeparator}child');
    childDir.createSync(recursive: true);
    File('${childDir.path}${Platform.pathSeparator}child.json').writeAsStringSync(
      jsonEncode({
        'id': 'child',
        'inheritsFrom': 'parent',
        'libraries': [
          _mainJar('com.shared:lib:2.0'),
          _mainJar('com.shared:same:1.0'),
        ],
      }),
    );
    // 用 mergeWithParent 的路径：load(child) 会自动合并 parent。
    final meta = VersionMeta.load(_versions, 'child', warnings: <String>[]);
    final lib = meta.libraries.where((l) => l.artifactName == 'lib').toList();
    expect(lib.map((l) => l.version).toSet(), {'1.0', '2.0'},
        reason: '原始列表保留不同版本（规则互斥的变体不能提前丢）');
    // 平台解析后：同一变体只留子版本 2.0。
    final resolved = meta.librariesFor(OsContext.windows, const {});
    final resolvedLib =
        resolved.where((l) => l.artifactName == 'lib').toList();
    expect(resolvedLib.map((l) => l.version).toList(), ['2.0'],
        reason: '同变体子版本覆盖父版本');
    // 完全相同的条目（同 name 同版本）仍然去重。
    final same = meta.libraries.where((l) => l.artifactName == 'same').toList();
    expect(same.length, 1);

    // 启动 classpath 只能出现子版本，不能把父版本旧 jar 也挂上（否则旧版在前）。
    final plan = buildLaunchPlan(
      LaunchSettings(
        minecraftDir: _tmp.path,
        versionId: 'child',
        javaPath: 'java',
      ),
      checkFiles: false,
    );
    final cp = plan.jvmArgs[plan.jvmArgs.indexOf('-cp') + 1];
    final sep = Platform.pathSeparator;
    expect(cp, contains('${sep}lib${sep}2.0${sep}'));
    expect(cp, isNot(contains('${sep}lib${sep}1.0${sep}')));
  });

  test('1.12.2 原版父子继承：Windows 的 lwjgl 2.9.4 不被仅 osx 的 2.9.2 覆盖', () {
    // 还原 1.12.2 原版 json 的 lwjgl 两组条目 + 继承它的 Forge profile。
    final osxOnly = [
      {
        'action': 'allow',
        'os': {'name': 'osx'},
      },
    ];
    final notOsx = [
      {'action': 'allow'},
      {
        'action': 'disallow',
        'os': {'name': 'osx'},
      },
    ];
    Map<String, dynamic> lwjgl(String v, List<dynamic> rules) => {
          'name': 'org.lwjgl.lwjgl:lwjgl:$v',
          'rules': rules,
          'downloads': {
            'artifact': {
              'path': 'org/lwjgl/lwjgl/lwjgl/$v/lwjgl-$v.jar',
            },
          },
        };
    Map<String, dynamic> lwjglUtil(String v, List<dynamic> rules) => {
          'name': 'org.lwjgl.lwjgl:lwjgl_util:$v',
          'rules': rules,
          'downloads': {
            'artifact': {
              'path': 'org/lwjgl/lwjgl/lwjgl_util/$v/lwjgl_util-$v.jar',
            },
          },
        };
    Map<String, dynamic> lwjglPlatform(String v, List<dynamic> rules) => {
          'name': 'org.lwjgl.lwjgl:lwjgl-platform:$v',
          'rules': rules,
          'downloads': {
            'artifact': {
              'path': 'org/lwjgl/lwjgl/lwjgl-platform/$v/lwjgl-platform-$v.jar',
            },
            'classifiers': {
              'natives-windows': {
                'path': 'org/lwjgl/lwjgl/lwjgl-platform/$v/lwjgl-platform-$v-natives-windows.jar',
              },
            },
          },
          'natives': {'windows': 'natives-windows'},
        };
    Directory('$_versions${Platform.pathSeparator}1.12.2').createSync(recursive: true);
    File('$_versions${Platform.pathSeparator}1.12.2${Platform.pathSeparator}1.12.2.json')
        .writeAsStringSync(jsonEncode({
      'id': '1.12.2',
      'mainClass': 'net.minecraft.client.main.Main',
      'libraries': [
        lwjgl('2.9.4-nightly-20150209', notOsx),
        lwjglUtil('2.9.4-nightly-20150209', notOsx),
        lwjglPlatform('2.9.4-nightly-20150209', notOsx),
        lwjgl('2.9.2-nightly-20140822', osxOnly),
        lwjglUtil('2.9.2-nightly-20140822', osxOnly),
        lwjglPlatform('2.9.2-nightly-20140822', osxOnly),
      ],
    }));
    Directory('$_versions${Platform.pathSeparator}1.12.2-forge-14.23.5.2859')
        .createSync(recursive: true);
    File('$_versions${Platform.pathSeparator}1.12.2-forge-14.23.5.2859'
            '${Platform.pathSeparator}1.12.2-forge-14.23.5.2859.json')
        .writeAsStringSync(jsonEncode({
      'id': '1.12.2-forge-14.23.5.2859',
      'inheritsFrom': '1.12.2',
      'libraries': [_mainJar('net.minecraftforge:forge:1.12.2-14.23.5.2859')],
    }));
    final meta = VersionMeta.load(_versions, '1.12.2-forge-14.23.5.2859',
        warnings: <String>[]);
    final allowed = meta.libraries
        .where((l) => l.allows(OsContext.windows, const {}))
        .where((l) => l.name.startsWith('org.lwjgl.lwjgl:lwjgl'))
        .toList();
    // Windows 下只有 2.9.4 三条（lwjgl / lwjgl_util / lwjgl-platform natives）。
    const expected = {
      'org.lwjgl.lwjgl:lwjgl:2.9.4-nightly-20150209',
      'org.lwjgl.lwjgl:lwjgl_util:2.9.4-nightly-20150209',
      'org.lwjgl.lwjgl:lwjgl-platform:2.9.4-nightly-20150209',
    };
    expect(allowed.map((l) => l.name).toSet(), expected);
    // 平台解析后的生效列表同样是 2.9.4 三条，且不重复。
    final resolved = meta
        .librariesFor(OsContext.windows, const {})
        .where((l) => l.name.startsWith('org.lwjgl.lwjgl:lwjgl'))
        .map((l) => l.name)
        .toList();
    expect(resolved.length, 3);
    expect(resolved.toSet(), expected);
  });

  test('拆分的 classifiers-only 原生条目不会覆盖同坐标主 jar', () {
    _writeVersion('split_flat', [
      _mainJar('org.lwjgl.lwjgl:lwjgl-platform:2.9.4'),
      {
        'name': 'org.lwjgl.lwjgl:lwjgl-platform:2.9.4',
        'downloads': {
          'classifiers': {
            'natives-windows': {
              'path': 'org/lwjgl/lwjgl/lwjgl-platform/2.9.4/'
                  'lwjgl-platform-2.9.4-natives-windows.jar',
            },
          },
        },
      },
    ]);
    final meta = VersionMeta.load(_versions, 'split_flat', warnings: <String>[]);
    expect(meta.libraries.length, 2, reason: '主 jar 与无 natives 字段的原生条目都要保留');
    final resolved = meta.librariesFor(OsContext.windows, const {});
    expect(resolved.length, 2, reason: '两者变体键不同，解析后仍都应存在');
    final plan = buildLaunchPlan(
      LaunchSettings(
        minecraftDir: _tmp.path,
        versionId: 'split_flat',
        javaPath: 'java',
      ),
      checkFiles: false,
    );
    final cp = plan.jvmArgs[plan.jvmArgs.indexOf('-cp') + 1];
    expect(cp, contains('2.9.4.jar'), reason: '主 jar 必须留在 classpath');
    expect(plan.nativeExtractions.single.jarPath,
        contains('lwjgl-platform-2.9.4-natives-windows.jar'));
  });

  test('只有 classifiers 没有 natives 字段的条目也认作原生库', () {
    final lib = Library.fromJson({
      'name': 'org.lwjgl.lwjgl:lwjgl-platform:2.9.4',
      'downloads': {
        'classifiers': {
          'natives-windows': {
            'path': 'org/lwjgl/lwjgl/lwjgl-platform/2.9.4/'
                'lwjgl-platform-2.9.4-natives-windows.jar',
          },
        },
      },
    });
    expect(lib.needsNativeExtraction, isTrue);
    expect(lib.nativeClassifier(OsContext.windows), 'natives-windows');
  });
}
