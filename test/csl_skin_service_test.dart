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

  test('带披风时把 options.txt 的 modelPart_cape 改成 true 并保留其它设置', () {
    final options = File('${tmp.path}${Platform.pathSeparator}options.txt');
    options.writeAsStringSync('modelPart_cape:false\r\nmodelPart_jacket:true\r\n');
    expect(ensureCapeModelPartEnabled(tmp.path), isTrue);
    final text = options.readAsStringSync();
    expect(text, contains('modelPart_cape:true'));
    expect(text, contains('modelPart_jacket:true'));
    expect(text, contains('\r\n'));
    final bak = File('${options.path}.mcworkshop.capebak');
    expect(bak.existsSync(), isTrue);
    expect(bak.readAsStringSync(), contains('modelPart_cape:false'));
  });

  test('modelPart_cape 已是 true 或缺失时都能确保开启', () {
    final options = File('${tmp.path}${Platform.pathSeparator}options.txt');
    options.writeAsStringSync('modelPart_cape:true\nmodelPart_hat:true\n');
    expect(ensureCapeModelPartEnabled(tmp.path), isTrue);
    expect(options.readAsStringSync(), contains('modelPart_cape:true'));

    options.writeAsStringSync('modelPart_hat:true\n');
    expect(ensureCapeModelPartEnabled(tmp.path), isTrue);
    expect(options.readAsStringSync(), contains('modelPart_cape:true'));
    expect(options.readAsStringSync(), contains('modelPart_hat:true'));
  });

  test('找不到 options.txt 时返回 false，不抛异常', () {
    expect(ensureCapeModelPartEnabled(tmp.path), isFalse);
  });

  test('关闭 Epic Fight 化妆品披风，保留其它配置并留备份', () {
    final configDir = Directory('${tmp.path}${Platform.pathSeparator}config');
    configDir.createSync(recursive: true);
    final config = File('${configDir.path}${Platform.pathSeparator}epicfight-client.toml');
    config.writeAsStringSync(
      '\tenable_cosmetics = true\n\tenable_pov_action = false\n',
    );
    expect(disableEpicFightCosmetics(tmp.path), isTrue);
    final text = config.readAsStringSync();
    expect(text, contains('enable_cosmetics = false'));
    expect(text, isNot(contains('enable_cosmetics = true')));
    expect(text, contains('enable_pov_action = false'));
    final bak = File('${config.path}.mcworkshop.capebak');
    expect(bak.existsSync(), isTrue);
    expect(bak.readAsStringSync(), contains('enable_cosmetics = true'));
  });

  test('Epic Fight 配置缺失或已是 false 时不改动', () {
    expect(disableEpicFightCosmetics(tmp.path), isFalse);
    final configDir = Directory('${tmp.path}${Platform.pathSeparator}config');
    configDir.createSync(recursive: true);
    final config = File('${configDir.path}${Platform.pathSeparator}epicfight-client.toml');
    config.writeAsStringSync('enable_cosmetics = false\n');
    expect(disableEpicFightCosmetics(tmp.path), isFalse);
    expect(config.readAsStringSync(), 'enable_cosmetics = false\n');
  });

  test('Epic Fight 无空格写法也能关闭，注释行不动', () {
    final configDir = Directory('${tmp.path}${Platform.pathSeparator}config');
    configDir.createSync(recursive: true);
    final config = File('${configDir.path}${Platform.pathSeparator}epicfight-client.toml');
    config.writeAsStringSync(
      '# enable_cosmetics = true\r\n\tenable_cosmetics=true\r\n\tenable_pov_action=false\r\n',
    );
    expect(disableEpicFightCosmetics(tmp.path), isTrue);
    final text = config.readAsStringSync();
    expect(text, contains('# enable_cosmetics = true'));
    expect(text, contains('enable_cosmetics=false'));
    expect(text, isNot(contains('\tenable_cosmetics=true')));
    expect(text, contains('enable_pov_action=false'));
    expect(text, contains('\r\n'));
  });

  test('Epic Fight 配置在版本隔离的上一级目录也能命中', () {
    final gameDir = Directory('${tmp.path}${Platform.pathSeparator}versions${Platform.pathSeparator}Immersive Fight 4.1');
    gameDir.createSync(recursive: true);
    final configDir = Directory('${tmp.path}${Platform.pathSeparator}config');
    configDir.createSync(recursive: true);
    final config = File('${configDir.path}${Platform.pathSeparator}epicfight-client.toml');
    config.writeAsStringSync('enable_cosmetics = true\n');
    expect(disableEpicFightCosmetics(gameDir.path), isTrue);
    expect(config.readAsStringSync(), contains('enable_cosmetics = false'));
  });
}
