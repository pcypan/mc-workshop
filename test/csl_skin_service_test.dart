import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/csl_skin_service.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('csl_skin_test_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String cslDir() => '${tmp.path}${Platform.pathSeparator}CustomSkinLoader';
  String cfgPath() => '${cslDir()}${Platform.pathSeparator}CustomSkinLoader.json';

  void writeConfig([List<dynamic>? loadlist]) {
    Directory(cslDir()).createSync(recursive: true);
    final list = loadlist ?? [
      {'name': 'Mojang', 'type': 'MojangAPI'},
      {'name': 'LocalSkin', 'type': 'Legacy', 'checkPNG': true, 'skin': 'wrong/path.png'},
    ];
    File(cfgPath()).writeAsStringSync(
      jsonEncode({'version': '14.18.1', 'loadlist': list}),
    );
  }

  final skin = List<int>.generate(100, (i) => i % 256);
  final cape = List<int>.generate(64, (i) => (i * 2) % 256);

  test('未装 CSL 的实例跳过同步，零副作用', () {
    final r = syncSkinToCsl(
      gameDir: tmp.path,
      username: 'Steve',
      skinBytes: skin,
    );
    expect(r.applied, isFalse);
    expect(Directory(cslDir()).existsSync(), isFalse);
  });

  test('同步皮肤与披风到 LocalSkin/skins|capes/{USERNAME}.png', () {
    writeConfig();
    final r = syncSkinToCsl(
      gameDir: tmp.path,
      username: 'Steve',
      skinBytes: skin,
      capeBytes: cape,
    );
    expect(r.applied, isTrue);
    expect(r.message, contains('Steve.png'));
    final skinFile = File('${cslDir()}${Platform.pathSeparator}LocalSkin${Platform.pathSeparator}skins${Platform.pathSeparator}Steve.png');
    final capeFile = File('${cslDir()}${Platform.pathSeparator}LocalSkin${Platform.pathSeparator}capes${Platform.pathSeparator}Steve.png');
    expect(skinFile.existsSync(), isTrue);
    expect(skinFile.readAsBytesSync(), equals(skin));
    expect(capeFile.readAsBytesSync(), equals(cape));
  });

  test('无披风时不写 capes 文件', () {
    writeConfig();
    syncSkinToCsl(gameDir: tmp.path, username: 'Alex', skinBytes: skin);
    final capeFile = File('${cslDir()}${Platform.pathSeparator}LocalSkin${Platform.pathSeparator}capes${Platform.pathSeparator}Alex.png');
    expect(capeFile.existsSync(), isFalse);
  });

  test('LocalSkin loader 被提升到 loadlist 第一位并指向本地路径', () {
    writeConfig();
    syncSkinToCsl(gameDir: tmp.path, username: 'Steve', skinBytes: skin);
    final cfg = jsonDecode(File(cfgPath()).readAsStringSync()) as Map<String, dynamic>;
    final list = cfg['loadlist'] as List;
    expect(list.first['name'], 'LocalSkin');
    expect(list.first['type'], 'Legacy');
    expect(list.first['skin'], 'LocalSkin/skins/{USERNAME}.png');
    expect(list.first['cape'], 'LocalSkin/capes/{USERNAME}.png');
    expect(list.first['checkPNG'], isFalse);
    // 其他 loader 仍在，不破坏整合包配置。
    expect(list.any((e) => e['name'] == 'Mojang'), isTrue);
  });

  test('配置里没有 LocalSkin 时补一条，不重复插入', () {
    writeConfig([
      {'name': 'Mojang', 'type': 'MojangAPI'},
    ]);
    syncSkinToCsl(gameDir: tmp.path, username: 'Steve', skinBytes: skin);
    syncSkinToCsl(gameDir: tmp.path, username: 'Steve', skinBytes: skin);
    final cfg = jsonDecode(File(cfgPath()).readAsStringSync()) as Map<String, dynamic>;
    final list = cfg['loadlist'] as List;
    expect(list.where((e) => e['name'] == 'LocalSkin').length, 1);
    expect(list.first['name'], 'LocalSkin');
  });

  test('首次改动留 .bak 备份原配置', () {
    writeConfig();
    final before = File(cfgPath()).readAsStringSync();
    syncSkinToCsl(gameDir: tmp.path, username: 'Steve', skinBytes: skin);
    final bak = File('${cfgPath()}.mcworkshop.bak');
    expect(bak.existsSync(), isTrue);
    expect(bak.readAsStringSync(), before);
  });

  test('用户名中的非法路径字符被清洗', () {
    writeConfig();
    final r = syncSkinToCsl(
      gameDir: tmp.path,
      username: 'a/b\\c:d',
      skinBytes: skin,
    );
    expect(r.applied, isTrue);
    final skinFile = File('${cslDir()}${Platform.pathSeparator}LocalSkin${Platform.pathSeparator}skins${Platform.pathSeparator}a_b_c_d.png');
    expect(skinFile.existsSync(), isTrue);
  });

  test('配置损坏时不抛异常，皮肤文件仍写入', () {
    Directory(cslDir()).createSync(recursive: true);
    File(cfgPath()).writeAsStringSync('{ not json');
    final r = syncSkinToCsl(gameDir: tmp.path, username: 'Steve', skinBytes: skin);
    expect(r.applied, isTrue);
    final skinFile = File('${cslDir()}${Platform.pathSeparator}LocalSkin${Platform.pathSeparator}skins${Platform.pathSeparator}Steve.png');
    expect(skinFile.existsSync(), isTrue);
  });
}
