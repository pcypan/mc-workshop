/// 旧布局 `<安装目录>/versions` → `<安装目录>/.minecraft/versions` 迁移。
///
/// 锁住三条底线：搬走、不覆盖同名、搬空才删壳。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/legacy_versions_migration.dart';

void main() {
  late Directory tmp;
  late String install;
  late String root;
  final sep = Platform.pathSeparator;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('legacy_versions');
    install = '${tmp.path}${sep}app';
    root = '$install$sep.minecraft';
    Directory(install).createSync(recursive: true);
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  void makeVersion(String base, String id, {String? jarBody}) {
    final d = Directory('$base${sep}versions$sep$id')
      ..createSync(recursive: true);
    File('${d.path}$sep$id.json').writeAsStringSync('{"id":"$id"}');
    File(
      '${d.path}$sep$id.jar',
    ).writeAsStringSync(jarBody ?? 'jar-$id');
  }

  test('把旧 versions 整个搬进 .minecraft/versions，并删掉空壳', () {
    makeVersion(install, '1.21.1');
    makeVersion(install, '1.20.1');

    final r = migrateLegacyVersionsDir(installDir: install, newRoot: root);
    expect(r.moved, 2);
    expect(r.skipped, 0);
    expect(r.failed, 0);

    expect(
      File('$root${sep}versions${sep}1.21.1${sep}1.21.1.jar').existsSync(),
      isTrue,
    );
    expect(
      File('$root${sep}versions${sep}1.20.1${sep}1.20.1.json').existsSync(),
      isTrue,
    );
    // 搬空后旧壳不应留下，避免下次启动重复处理。
    expect(Directory('$install${sep}versions').existsSync(), isFalse);
  });

  test('目标已有同名版本时跳过，保留目标内容不覆盖', () {
    makeVersion(install, '1.20.1', jarBody: 'old');
    makeVersion(root, '1.20.1', jarBody: 'current');
    makeVersion(install, '1.21.1');

    final r = migrateLegacyVersionsDir(installDir: install, newRoot: root);
    expect(r.moved, 1);
    expect(r.skipped, 1);

    // 目标里的现役实例没被动过。
    expect(
      File('$root${sep}versions${sep}1.20.1${sep}1.20.1.jar').readAsStringSync(),
      'current',
    );
    // 被跳过的那份仍留在旧位置，等用户自己决定。
    expect(
      File('$install${sep}versions${sep}1.20.1${sep}1.20.1.jar')
          .readAsStringSync(),
      'old',
    );
    // 有残留就不删壳。
    expect(Directory('$install${sep}versions').existsSync(), isTrue);
  });

  test('源目录不存在 / 路径相同：全部返回 0，不创建任何东西', () {
    final a = migrateLegacyVersionsDir(installDir: install, newRoot: root);
    expect(a.moved + a.skipped + a.failed, 0);
    expect(Directory('$root${sep}versions').existsSync(), isFalse);

    final b = migrateLegacyVersionsDir(installDir: install, newRoot: install);
    expect(b.moved + b.skipped + b.failed, 0);
  });

  test('空 versions 壳不处理、也不报失败', () {
    Directory('$install${sep}versions').createSync(recursive: true);
    final r = migrateLegacyVersionsDir(installDir: install, newRoot: root);
    expect(r.moved, 0);
    expect(r.failed, 0);
    expect(Directory('$root${sep}versions').existsSync(), isFalse);
  });

  test('启动迁移：清掉失效的安装目录条目、切游戏根、写标记', () {
    makeVersion(install, '1.21.1');
    final dataDir = '${tmp.path}${sep}data';
    Directory(dataDir).createSync();
    File('$dataDir${sep}launcher.json').writeAsStringSync(
      '{"minecraftDir":"${install.replaceAll('\\', '\\\\')}",'
      '"gameLibrary":[{"key":"x","root":"'
      '${install.replaceAll('\\', '\\\\')}",'
      '"id":"1.21.1","displayName":"1.21.1","mcVersion":"1.21.1",'
      '"loader":"vanilla","modsCount":0,"launchable":true,'
      '"isolated":false,"isStar":false,"hidden":false}],'
      '"username":"Steve"}',
    );

    final r = migrateLegacyVersionsOnStartup(
      dataDir: dataDir,
      installDir: install,
      newRoot: root,
    );
    expect(r.moved, 1);

    final saved =
        jsonDecode(File('$dataDir${sep}launcher.json').readAsStringSync())
            as Map<String, dynamic>;
    expect(saved['legacyVersionsMerged'], isTrue);
    // 失效条目清掉后立刻按新根补登记：工作台/版本管理不会出现空列表。
    final lib = saved['gameLibrary'] as List;
    expect(lib, hasLength(1));
    final e = lib.first as Map<String, dynamic>;
    expect(e['id'], '1.21.1');
    expect(
      (e['root'] as String).replaceAll('\\', '/').toLowerCase(),
      root.replaceAll('\\', '/').toLowerCase(),
    );
    expect(
      (saved['minecraftDir'] as String).replaceAll('\\', '/').toLowerCase(),
      root.replaceAll('\\', '/').toLowerCase(),
    );

    // 幂等：第二次直接返回 0。
    final again = migrateLegacyVersionsOnStartup(
      dataDir: dataDir,
      installDir: install,
      newRoot: root,
    );
    expect(again.moved + again.skipped + again.failed, 0);
  });
}
