/// 回归：整合包版本校验必须能找到「游戏目录」里已安装的版本，
/// 而不是只查整合包的安装目标目录。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';

void _writeZip(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  File(path).writeAsBytesSync(ZipEncoder().encode(archive)!);
}

void main() {
  late Directory tmp;
  late String sep;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('verroot');
    sep = Platform.pathSeparator;
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String makePack(String mc) {
    final p = '${tmp.path}${sep}pack.mrpack';
    _writeZip(p, {
      'modrinth.index.json': utf8.encode(jsonEncode({
        'name': '测试包',
        'dependencies': {'minecraft': mc},
        'files': <dynamic>[],
      })),
      'overrides/options.txt': utf8.encode('x'),
    });
    return p;
  }

  test('版本在游戏目录、安装到独立目录时，传入游戏目录作为 versionRoots 后应安装成功',
      () async {
    final game = Directory('${tmp.path}${sep}game');
    Directory('${game.path}${sep}versions${sep}1.20.1-forge')
        .createSync(recursive: true);
    final install = Directory('${tmp.path}${sep}installed')
      ..createSync(recursive: true);
    final (count, name) = await installModpack(
      makePack('1.20.1'),
      install.path,
      versionRoots: [game.path],
    );
    expect(name, '测试包');
    expect(count, 1);
  });

  test('传入多个游戏根时，任一含有对应版本即通过', () async {
    final other = Directory('${tmp.path}${sep}other');
    final game = Directory('${tmp.path}${sep}game');
    Directory('${game.path}${sep}versions${sep}1.20.1-fabric')
        .createSync(recursive: true);
    final install = Directory('${tmp.path}${sep}installed')
      ..createSync(recursive: true);
    final (count, _) = await installModpack(
      makePack('1.20.1'),
      install.path,
      // other 在前且无版本，game 在后有版本——应继续找到 game。
      versionRoots: [other.path, game.path],
    );
    expect(count, 1);
  });

  test('所有目录都没有对应版本时仍报错', () async {
    final game = Directory('${tmp.path}${sep}game');
    Directory('${game.path}${sep}versions${sep}1.19.2')
        .createSync(recursive: true);
    final install = Directory('${tmp.path}${sep}installed')
      ..createSync(recursive: true);
    await expectLater(
      installModpack(
        makePack('1.20.1'),
        install.path,
        versionRoots: [game.path],
      ),
      throwsA(isA<Exception>().having(
        (e) => e.toString(),
        'message',
        contains('1.20.1'),
      )),
    );
  });
}
