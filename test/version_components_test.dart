// 已装版本组件增删：直接读写原始 json、备份回滚、继承库 deny 屏蔽。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/version_components.dart';
import 'package:test/test.dart';

late Directory _tmp;
late String _versions;
late String _parentJson;
late String _childJson;

final _sep = Platform.pathSeparator;

Map<String, dynamic> lib(String name, {List<dynamic>? rules}) => <String, dynamic>{
  'name': name,
  'rules': ?rules,
};

void write(String path, Map<String, dynamic> json) =>
    File(path).writeAsStringSync(jsonEncode(json));

Map<String, dynamic> read(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

List<dynamic> libs(String path) => (read(path)['libraries'] as List?) ?? const [];

void main() {
  setUp(() {
    _tmp = Directory.systemTemp.createTempSync('vc_test_');
    _versions = '${_tmp.path}${_sep}versions';
    Directory('$_versions${_sep}parent').createSync(recursive: true);
    Directory('$_versions${_sep}child').createSync(recursive: true);
    _parentJson = '$_versions${_sep}parent${_sep}parent.json';
    _childJson = '$_versions${_sep}child${_sep}child.json';
    write(_parentJson, {
      'id': 'parent',
      'libraries': [
        lib('com.parent:parentlib:1.0'),
        lib('com.shared:shared:1.0'),
      ],
    });
    write(_childJson, {
      'id': 'child',
      'inheritsFrom': 'parent',
      'libraries': [
        lib('com.shared:shared:2.0'),
        lib('com.child:childlib:1.0'),
      ],
    });
  });

  tearDown(() {
    if (_tmp.existsSync()) _tmp.deleteSync(recursive: true);
  });

  test('组件列表：父子合并，同 key 子覆盖父，标注继承来源', () {
    final entries = listComponents(_childJson);
    final byName = {for (final e in entries) e.name.split(':')[1]: e};

    expect(byName.keys, containsAll(['parentlib', 'shared', 'childlib']));
    expect(byName['parentlib']!.inherited, isTrue);
    expect(byName['parentlib']!.version, '1.0');
    expect(byName['shared']!.inherited, isFalse);
    expect(byName['shared']!.version, '2.0', reason: '子版本同 key 应覆盖父版本');
    expect(byName['childlib']!.inherited, isFalse);
    expect(entries.every((e) => e.status == ComponentStatus.enabled), isTrue);
  });

  test('移除继承库：追加 deny 屏蔽，不改父 json', () {
    final parentBefore = File(_parentJson).readAsStringSync();
    final r = removeLibraryComponent(
      _childJson,
      'com.parent:parentlib:',
      name: 'com.parent:parentlib:1.0',
    );

    expect(r.ok, isTrue);
    expect(File(_parentJson).readAsStringSync(), parentBefore);

    final self = libs(_childJson);
    final deny = self.any((l) =>
        l is Map &&
        l['name'] == 'com.parent:parentlib:1.0' &&
        (l['rules'] as List?)?.any(
              (x) => x is Map && x['action'] == 'deny',
            ) ==
            true);
    expect(deny, isTrue);

    final entry = listComponents(_childJson)
        .firstWhere((e) => e.name.contains('parentlib'));
    expect(entry.status, ComponentStatus.denied);
  });

  test('已屏蔽的继承库可恢复：删掉 deny 项，父库重新生效', () {
    removeLibraryComponent(
      _childJson,
      'com.parent:parentlib:',
      name: 'com.parent:parentlib:1.0',
    );
    expect(
      listComponents(_childJson)
          .firstWhere((e) => e.name.contains('parentlib'))
          .status,
      ComponentStatus.denied,
    );

    final r = removeLibraryComponent(
      _childJson,
      'com.parent:parentlib:',
      unblock: true,
    );
    expect(r.ok, isTrue);
    final entry = listComponents(_childJson)
        .firstWhere((e) => e.name.contains('parentlib'));
    expect(entry.status, ComponentStatus.enabled);
    expect(entry.inherited, isTrue);
  });

  test('移除本版本实体库：直接删，不追加 deny', () {
    final r = removeLibraryComponent(_childJson, 'com.child:childlib:');
    expect(r.ok, isTrue);
    expect(
      listComponents(_childJson).any((e) => e.name.contains('childlib')),
      isFalse,
    );
    expect(
      libs(_childJson).any(
        (l) => l is Map && (l['rules'] as List?) != null,
      ),
      isFalse,
    );
  });

  test('添加组件：新增、覆盖同 key，并生成备份', () {
    final r = addLibraryComponent(
      _childJson,
      lib('org.example:newmod:3.2'),
    );
    expect(r.ok, isTrue);
    expect(r.backupPath, isNotNull);
    expect(File(r.backupPath!).existsSync(), isTrue);
    expect(
      listComponents(_childJson).any((e) => e.name.contains('newmod')),
      isTrue,
    );

    final r2 = addLibraryComponent(
      _childJson,
      lib('org.example:newmod:4.0'),
    );
    expect(r2.ok, isTrue);
    final entry = listComponents(_childJson)
        .firstWhere((e) => e.name.contains('newmod'));
    expect(entry.version, '4.0');
    expect(
      libs(_childJson).where(
        (l) => l is Map && (l['name'] as String?) == 'org.example:newmod:4.0',
      ).length,
      1,
      reason: '同 key 不应留下重复项',
    );
  });

  test('添加组件会替换 deny 项，使组件重新生效', () {
    removeLibraryComponent(
      _childJson,
      'com.parent:parentlib:',
      name: 'com.parent:parentlib:1.0',
    );
    final r = addLibraryComponent(
      _childJson,
      lib('com.parent:parentlib:2.0'),
    );
    expect(r.ok, isTrue);
    final entry = listComponents(_childJson)
        .firstWhere((e) => e.name.contains('parentlib'));
    expect(entry.status, ComponentStatus.enabled);
    expect(entry.version, '2.0');
  });

  test('从备份恢复：内容逐字还原', () {
    final before = File(_childJson).readAsStringSync();
    final r = addLibraryComponent(_childJson, lib('org.example:tmp:1.0'));
    expect(File(_childJson).readAsStringSync(), isNot(before));

    expect(restoreVersionJsonBackup(_childJson, r.backupPath!), isTrue);
    expect(File(_childJson).readAsStringSync(), before);
  });

  List<FileSystemEntity> backupPaths() => Directory(File(_childJson).parent.path)
      .listSync()
      .where((e) => e.path.contains('.components.bak.'))
      .toList();

  test('恢复备份会先备份当前内容（兑现弹窗承诺，可二次撤销）', () {
    final original = File(_childJson).readAsStringSync();
    final r = addLibraryComponent(_childJson, lib('org.example:tmp:1.0'));
    final modified = File(_childJson).readAsStringSync();
    expect(modified, isNot(original));
    final backupsBefore = backupPaths().length;

    expect(restoreVersionJsonBackup(_childJson, r.backupPath!), isTrue);
    expect(File(_childJson).readAsStringSync(), original);

    // 恢复前应把「改过的当前内容」再备份一份，用户可反悔重做。
    expect(backupPaths().length, greaterThan(backupsBefore));
    final newest = backupPaths()
      ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
    expect(File(newest.first.path).readAsStringSync(), modified);
  });

  test('损坏的 json 不会破坏原文件，操作返回失败', () {
    File(_childJson).writeAsStringSync('{ this is not json');
    final r = addLibraryComponent(_childJson, lib('org.example:x:1'));
    expect(r.ok, isFalse);
    expect(File(_childJson).readAsStringSync(), '{ this is not json');
    expect(
      removeLibraryComponent(_childJson, 'com.child:childlib:').ok,
      isFalse,
    );
  });

  test('父 json 路径解析：识别 inheritsFrom，父缺失时返回 null', () {
    expect(resolveParentJsonPath(_childJson), _parentJson);
    write(_childJson, {'id': 'child', 'libraries': []});
    expect(resolveParentJsonPath(_childJson), isNull);
  });

  test('规则互斥的同变体多版本（1.12.2 lwjgl）：组件列表保留 Windows 可用版本', () {
    // 1.12.2 原版 json 的典型写法：2.9.4 仅非 osx，2.9.2 仅 osx（后出现）。
    // 组件列表不能按「同变体后出现者胜」把 2.9.4 挤成 otherPlatform。
    write(_childJson, {
      'id': 'child',
      'libraries': [
        lib('org.lwjgl.lwjgl:lwjgl:2.9.4-nightly-20150209', rules: [
          {'action': 'allow'},
          {'action': 'disallow', 'os': {'name': 'osx'}},
        ]),
        lib('org.lwjgl.lwjgl:lwjgl:2.9.2-nightly-20140822', rules: [
          {'action': 'allow', 'os': {'name': 'osx'}},
        ]),
      ],
    });
    final entries = listComponents(_childJson)
        .where((e) => e.name.startsWith('org.lwjgl.lwjgl:lwjgl:'))
        .toList();
    final e = entries.single;
    // 同一变体只展示一条；展示的是 Windows 实际生效的 2.9.4，
    // 而不是被排在后面的仅 osx 的 2.9.2。
    expect(e.version, '2.9.4-nightly-20150209');
    expect(e.status, ComponentStatus.enabled);
  });

  test('同变体父子不同版本：移除只删实体项，不误删其他平台的规则条目', () {
    write(_childJson, {
      'id': 'child',
      'libraries': [
        lib('org.lwjgl.lwjgl:lwjgl:2.9.4', rules: [
          {'action': 'allow'},
          {'action': 'disallow', 'os': {'name': 'osx'}},
        ]),
        lib('org.lwjgl.lwjgl:lwjgl:2.9.2', rules: [
          {'action': 'allow', 'os': {'name': 'osx'}},
        ]),
      ],
    });
    // 列表展示 Windows 可用的那条（2.9.4），不因仅 osx 的 2.9.2 排在后面而误报
    final e = listComponents(_childJson)
        .firstWhere((e) => e.name.startsWith('org.lwjgl.lwjgl:lwjgl:'));
    expect(e.version, '2.9.4');
    expect(e.status, ComponentStatus.enabled);

    final r = removeLibraryComponent(_childJson, 'org.lwjgl.lwjgl:lwjgl:');
    expect(r.ok, isTrue);
    // 2.9.4 被删；仅 osx 的 2.9.2 规则条目不能被连带删掉
    expect(
      libs(_childJson).any((l) =>
          l is Map && (l['name'] as String?) == 'org.lwjgl.lwjgl:lwjgl:2.9.4'),
      isFalse,
    );
    expect(
      libs(_childJson).any((l) =>
          l is Map && (l['name'] as String?) == 'org.lwjgl.lwjgl:lwjgl:2.9.2'),
      isTrue,
    );
  });

  test('其他平台的库标记为 otherPlatform，不误报为被屏蔽', () {
    write(_childJson, {
      'id': 'child',
      'libraries': [
        lib('org.mac:onlymac:1.0', rules: [
          {'action': 'allow', 'os': {'name': 'osx'}},
          {'action': 'deny'},
        ]),
      ],
    });
    final e = listComponents(_childJson).single;
    expect(e.status, ComponentStatus.otherPlatform);
    expect(e.isDenied, isFalse);
  });
}
