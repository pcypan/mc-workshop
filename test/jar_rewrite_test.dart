// jar_rewrite.dart 回归测试：最高危的原地改写逻辑此前零测试覆盖。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/jar_rewrite.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart'
    show BackupFailedException, JarBackupMode;
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  List<int> makeJarBytes(Map<String, String> entries) {
    final archive = Archive();
    entries.forEach((name, text) {
      final bytes = utf8.encode(text);
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    });
    return ZipEncoder().encode(archive)!;
  }

  Map<String, String> readJar(String path) {
    final archive = ZipDecoder().decodeBytes(File(path).readAsBytesSync());
    return {
      for (final f in archive.files)
        f.name: utf8.decode(f.content as List<int>),
    };
  }

  setUp(() => tmp = Directory.systemTemp.createTempSync('jar_rewrite_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('成功改写指定条目，其余条目原样保留', () {
    final jar = p('demo.jar');
    File(jar).writeAsBytesSync(makeJarBytes({
      'assets/lang/en_us.json': '{"a":"A"}',
      'assets/lang/zh_cn.json': '{"a":"旧"}',
      'assets/textures/x.png': 'binary',
    }));
    final newZh = utf8.encode('{"a":"新"}');

    final (outPath, backup, signed) = rewriteJarEntries(
      jar,
      {'assets/lang/zh_cn.json': newZh},
      backupMode: JarBackupMode.none,
    );

    expect(outPath, jar);
    expect(backup, isNull);
    expect(signed, isFalse);
    final entries = readJar(jar);
    expect(entries['assets/lang/zh_cn.json'], '{"a":"新"}');
    expect(entries['assets/lang/en_us.json'], '{"a":"A"}');
    expect(entries['assets/textures/x.png'], 'binary');
  });

  test('copyDisabled 备份原版后才改写', () {
    final jar = p('demo.jar');
    final original = makeJarBytes({'a.txt': 'original'});
    File(jar).writeAsBytesSync(original);

    final (_, backup, _) = rewriteJarEntries(
      jar,
      {'a.txt': utf8.encode('translated')},
      backupMode: JarBackupMode.copyDisabled,
    );

    expect(backup, '$jar.disabled');
    expect(File('$jar.disabled').readAsBytesSync(), original);
    expect(readJar(jar)['a.txt'], 'translated');
  });

  test('备份失败抛 BackupFailedException，原 jar 逐字节不变', () {
    final jar = p('demo.jar');
    final original = makeJarBytes({'a.txt': 'original'});
    File(jar).writeAsBytesSync(original);
    // 让备份目标变成目录，copySync 必然失败。
    Directory('$jar.disabled').createSync();

    expect(
      () => rewriteJarEntries(
        jar,
        {'a.txt': utf8.encode('translated')},
        backupMode: JarBackupMode.copyDisabled,
      ),
      throwsA(isA<BackupFailedException>()),
    );
    expect(File(jar).readAsBytesSync(), original);
  });

  test('baseArchive 参数可直接复用已解析内容', () {
    final jar = p('demo.jar');
    File(jar).writeAsBytesSync(makeJarBytes({'disk.txt': 'on disk'}));
    final prepared = Archive()
      ..addFile(ArchiveFile('prepared.txt', 8, utf8.encode('prepared')));

    rewriteJarEntries(
      jar,
      {'new.txt': utf8.encode('value')},
      backupMode: JarBackupMode.none,
      baseArchive: prepared,
    );

    final entries = readJar(jar);
    expect(entries['prepared.txt'], 'prepared');
    expect(entries['new.txt'], 'value');
    expect(entries['disk.txt'], isNull);
  });

  test('旧 backupDir 语义仍生成独立编号备份', () {
    final jar = p('demo.jar');
    final original = makeJarBytes({'a.txt': 'original'});
    File(jar).writeAsBytesSync(original);
    final backupDir = p('backups');

    final (_, backup, _) = rewriteJarEntries(
      jar,
      {'a.txt': utf8.encode('translated')},
      backupDir: backupDir,
    );

    expect(backup, isNotNull);
    expect(File(backup!).readAsBytesSync(), original);
    expect(readJar(jar)['a.txt'], 'translated');
  });
}
