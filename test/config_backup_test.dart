/// 配置备份测试：备份不得含明文 API Key（Key 在系统凭据库）；导入必须防路径穿越、
/// 覆盖前留备份、坏包不抛异常。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backup/config_backup.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late AppConfig cfg;
  late String sep;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('cfg_backup_test');
    cfg = AppConfig(dataDir: tmp.path);
    sep = Platform.pathSeparator;
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String p(String name) => '${tmp.path}$sep$name';

  void writeConfig([String key = 'sk-SECRET-123']) {
    File(p('config.json'))
        .writeAsStringSync(jsonEncode({'openaiKey': key, 'themeMode': 'dark'}));
  }

  String makeZip(Map<String, String> files, [String name = 'in.zip']) {
    final a = Archive();
    files.forEach((k, v) {
      a.addFile(ArchiveFile.bytes(k, utf8.encode(v)));
    });
    final path = p(name);
    File(path).writeAsBytesSync(ZipEncoder().encode(a));
    return path;
  }

  String readEntry(String zipPath, String name) {
    final a = ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync());
    final f = a.files.firstWhere((x) => x.name == name);
    return utf8.decode((f.content as List<int>).toList());
  }

  test('导出只含白名单文件，且不含明文 API Key', () {
    writeConfig('sk-KEEP-ME');
    File(p('glossary.json')).writeAsStringSync('{"hello":"你好"}');
    File(p('launcher.json')).writeAsStringSync('{"minecraftDir":"D:/mc"}');
    // 这些绝不能进备份包。
    File(p('translate_cache.json')).writeAsStringSync('CACHE-DATA');
    File(p('glossary.json.before_audit_123')).writeAsStringSync('SNAPSHOT');
    File(p('crash.txt')).writeAsStringSync('LOG');

    final r = exportConfigBackup(cfg);
    expect(r.ok, isTrue, reason: r.message);
    expect(File(r.path).existsSync(), isTrue);
    final a = ZipDecoder().decodeBytes(File(r.path).readAsBytesSync());
    final names = a.files.map((f) => f.name).toList();
    expect(names, contains('config/config.json'));
    expect(names, contains('config/glossary.json'));
    expect(names, contains('config/launcher.json'));
    expect(names, contains('README.txt'));
    expect(names, isNot(contains('config/translate_cache.json')));
    expect(names, isNot(contains('config/glossary.json.before_audit_123')));
    expect(names, isNot(contains('config/crash.txt')));

    // 关键：即使老配置残留明文 Key，备份也必须兜底脱敏。
    final savedCfg = readEntry(r.path, 'config/config.json');
    expect(savedCfg, isNot(contains('sk-KEEP-ME')));
    expect(savedCfg, contains('@secure-store'));
    expect(readEntry(r.path, 'README.txt'), contains('已脱敏'));
  });

  test('可指定完整输出路径（界面另存为用）', () {
    writeConfig();
    final out = p('my_backup.zip');
    final r = exportConfigBackup(
      cfg,
      options: ConfigBackupOptions(outputPath: out),
    );
    expect(r.ok, isTrue);
    expect(r.path, out);
    expect(File(out).existsSync(), isTrue);
  });

  test('没有配置文件时返回失败，不抛异常', () {
    final r = exportConfigBackup(cfg);
    expect(r.ok, isFalse);
    expect(r.message, contains('没有找到可备份'));
  });

  test('safeConfigBackupName 拒绝路径穿越与非白名单', () {
    expect(safeConfigBackupName('config/config.json'), 'config.json');
    expect(safeConfigBackupName('config/glossary.json'), 'glossary.json');
    expect(safeConfigBackupName('../config.json'), isNull);
    expect(safeConfigBackupName('config/../evil.json'), isNull);
    expect(safeConfigBackupName('config\\..\\evil.json'), isNull);
    expect(safeConfigBackupName('/config/config.json'), isNull);
    expect(safeConfigBackupName('C:/config/config.json'), isNull);
    expect(safeConfigBackupName('config/evil.json'), isNull);
    expect(safeConfigBackupName('config.json'), isNull);
    expect(safeConfigBackupName('config/sub/config.json'), isNull);
  });

  test('预览标记会被覆盖的文件，并忽略路径穿越项', () {
    writeConfig();
    final zip = makeZip({
      '../evil.txt': 'pwned',
      'config/config.json': '{"openaiKey":"sk-NEW"}',
      'config/launcher.json': '{"minecraftDir":"D:/new"}',
    });
    final prev = inspectConfigBackup(zip, tmp.path);
    expect(prev.ok, isTrue, reason: prev.message);
    expect(prev.entries.length, 2);
    expect(
      prev.entries.firstWhere((e) => e.name == 'config.json').overwrites,
      isTrue,
    );
    expect(
      prev.entries.firstWhere((e) => e.name == 'launcher.json').overwrites,
      isFalse,
    );
  });

  test('坏包、空包、非法 JSON 都拒绝且不抛异常', () {
    File(p('bad.zip')).writeAsStringSync('not a zip at all');
    expect(inspectConfigBackup(p('bad.zip'), tmp.path).ok, isFalse);

    final empty = makeZip({'config/unknown.json': '{}'}, 'empty.zip');
    expect(inspectConfigBackup(empty, tmp.path).ok, isFalse);

    final badJson = makeZip({'config/config.json': 'not json'}, 'badjson.zip');
    final prev = inspectConfigBackup(badJson, tmp.path);
    expect(prev.ok, isFalse);
    expect(prev.message, contains('不是合法的 JSON'));

    final r = importConfigBackup(badJson, cfg);
    expect(r.ok, isFalse);
  });

  test('导入覆盖前生成 .before_import 备份，原文件可恢复', () {
    writeConfig('sk-OLD');
    final zip = makeZip({
      'config/config.json': '{"openaiKey":"sk-NEW","themeMode":"light"}',
    });
    final r = importConfigBackup(zip, cfg, timestamp: 'TEST_STAMP');
    expect(r.ok, isTrue, reason: r.message);
    expect(r.files, contains('config.json'));
    expect(r.backups.length, 1);

    final bak = File(p('config.json.before_import_TEST_STAMP'));
    expect(bak.existsSync(), isTrue);
    expect(bak.readAsStringSync(), contains('sk-OLD'));
    expect(File(p('config.json')).readAsStringSync(), contains('sk-NEW'));
  });

  test('导入只写白名单文件，不产生越界文件', () {
    final zip = makeZip({
      'config/config.json': '{"openaiKey":"sk-X"}',
      '../evil.txt': 'pwned',
      'config/glossary.json': '{"a":"b"}',
    });
    final r = importConfigBackup(zip, cfg, timestamp: 'STAMP2');
    expect(r.ok, isTrue);
    expect(r.files, unorderedEquals(['config.json', 'glossary.json']));
    expect(File('${tmp.parent}${sep}evil.txt').existsSync(), isFalse);
    expect(
      Directory(tmp.path)
          .listSync()
          .whereType<File>()
          .any((f) => f.path.split(sep).last == 'evil.txt'),
      isFalse,
    );
  });

  test('写入中途失败会回滚已覆盖的文件，不留半套配置', () {
    // 准备两个会被覆盖的文件：config.json 与 glossary.json。
    writeConfig('sk-ORIGINAL');
    File(p('glossary.json')).writeAsStringSync('{"orig":"v"}');
    final zip = makeZip({
      'config/config.json': '{"openaiKey":"sk-NEW","themeMode":"light"}',
      'config/glossary.json': '{"new":"v"}',
    });

    // 制造写入失败：把 glossary.json 路径占位成一个同名目录。
    // 导入按字母序先写 config.json（成功），再写 glossary.json（rename 到目录失败）。
    File(p('glossary.json')).deleteSync();
    Directory(p('glossary.json')).createSync();

    final r = importConfigBackup(zip, cfg, timestamp: 'ROLLBACK');
    expect(r.ok, isFalse, reason: '写入失败应返回失败');
    expect(r.message, contains('回滚'), reason: '应报告回滚结果');
    // config.json 应已回滚成原始内容
    expect(File(p('config.json')).readAsStringSync(), contains('sk-ORIGINAL'));
    // 清理占位目录
    Directory(p('glossary.json')).deleteSync(recursive: true);
  });
}
