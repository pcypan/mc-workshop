/// 旧布局 `<安装目录>/installed` → `<安装目录>/.minecraft/versions` 迁移。
///
/// 与 versions 迁移同一套底线：搬走、不覆盖同名、搬空才删壳；另外多一条
/// 「搬完要能出现在版本管理里」——包根换了位置，旧条目全部失效。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/legacy_versions_migration.dart';

import 'support/temp_cleanup.dart';

void main() {
  late Directory tmp;
  late String install;
  late String root;
  final sep = Platform.pathSeparator;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('legacy_installed');
    install = '${tmp.path}${sep}app';
    root = '$install$sep.minecraft';
    Directory(install).createSync(recursive: true);
  });

  tearDown(() => deleteTempDirQuietly(tmp));

  String detail(LegacyVersionsResult r) =>
      'moved=${r.moved} skipped=${r.skipped} failed=${r.failed} '
      'error=${r.error}';

  /// 造一个自包含整合包根：`<base>/installed/<name>/versions/<id>/<id>.json`
  /// 加上包里自带的 mods。
  void makePack(
    String base,
    String name, {
    String id = '1.20.1',
    String sub = 'installed',
  }) {
    final pack = Directory('$base$sep$sub$sep$name')
      ..createSync(recursive: true);
    final ver = Directory('${pack.path}${sep}versions$sep$id')
      ..createSync(recursive: true);
    File('${ver.path}$sep$id.json').writeAsStringSync('{"id":"$id"}');
    File('${ver.path}$sep$id.jar').writeAsStringSync('jar-$name');
    final mods = Directory('${pack.path}${sep}mods')..createSync();
    File('${mods.path}$sep$name.jar').writeAsStringSync('mod-$name');
  }

  test('整个包根搬进 .minecraft/versions，包内结构不动', () {
    makePack(install, '整合包A');
    makePack(install, '整合包B', id: '1.21.1');

    final r = migrateLegacyInstalledDir(installDir: install, newRoot: root);
    expect(r.moved, 2, reason: detail(r));
    expect(r.skipped, 0, reason: detail(r));
    expect(r.failed, 0, reason: detail(r));

    // 包根是整体 rename 的：versions 和 mods 都还在原位（相对包根）。
    expect(
      File(
        '$root${sep}versions$sep整合包A${sep}versions${sep}1.20.1'
        '${sep}1.20.1.json',
      ).existsSync(),
      isTrue,
    );
    expect(
      File('$root${sep}versions$sep整合包A${sep}mods$sep整合包A.jar')
          .existsSync(),
      isTrue,
    );
    expect(
      File(
        '$root${sep}versions$sep整合包B${sep}versions${sep}1.21.1'
        '${sep}1.21.1.jar',
      ).existsSync(),
      isTrue,
    );
    // 搬空后旧壳不留下。
    expect(Directory('$install${sep}installed').existsSync(), isFalse);
  });

  test('目标已有同名包时跳过，保留现役那份', () {
    makePack(install, '同名包');
    makePack(root, '同名包', sub: 'versions');
    File('$root${sep}versions$sep同名包${sep}mods$sep同名包.jar')
        .writeAsStringSync('current');

    final r = migrateLegacyInstalledDir(installDir: install, newRoot: root);
    expect(r.moved, 0, reason: detail(r));
    expect(r.skipped, 1, reason: detail(r));
    expect(r.failed, 0, reason: detail(r));

    expect(
      File('$root${sep}versions$sep同名包${sep}mods$sep同名包.jar')
          .readAsStringSync(),
      'current',
    );
    // 被跳过的那份留在原地，等用户自己决定。
    expect(Directory('$install${sep}installed$sep同名包').existsSync(), isTrue);
    expect(Directory('$install${sep}installed').existsSync(), isTrue);
  });

  test('空 installed 壳 / 目录不存在：不建目标目录', () {
    final a = migrateLegacyInstalledDir(installDir: install, newRoot: root);
    expect(a.moved + a.skipped + a.failed, 0);
    expect(Directory('$root${sep}versions').existsSync(), isFalse);

    Directory('$install${sep}installed').createSync(recursive: true);
    final b = migrateLegacyInstalledDir(installDir: install, newRoot: root);
    expect(b.moved, 0);
    expect(Directory('$root${sep}versions').existsSync(), isFalse);
  });

  test('目标 versions 已存在（启动时默认目录会先建出来）也能搬入', () {
    // 真实启动顺序：ensureDefaultDownloadDirs 先建出空的 .minecraft/versions，
    // 迁移随后才跑到，所以「目标目录已存在」是主路径而不是边界。
    Directory('$root${sep}versions').createSync(recursive: true);
    makePack(install, '整合包C');

    final r = migrateLegacyInstalledDir(installDir: install, newRoot: root);
    expect(r.moved, 1, reason: detail(r));
    expect(r.failed, 0, reason: detail(r));
    expect(
      File('$root${sep}versions$sep整合包C${sep}versions${sep}1.20.1'
              '${sep}1.20.1.json')
          .existsSync(),
      isTrue,
    );
  });

  test('1.7.3～1.7.6 的 .minecraft/installed 并进 versions', () {
    makePack(root, '旧包', sub: 'installed');
    final r = migrateRootInstalledDir(root: root);
    expect(r.moved, 1, reason: detail(r));
    expect(r.failed, 0, reason: detail(r));
    expect(
      File(
        '$root${sep}versions$sep旧包${sep}versions${sep}1.20.1'
        '${sep}1.20.1.json',
      ).existsSync(),
      isTrue,
    );
    expect(Directory('$root${sep}installed').existsSync(), isFalse);
  });

  test('启动迁移：包搬到新根、旧条目换成新位置、写标记、可重复执行', () {
    makePack(install, '整合包A');
    final dataDir = '${tmp.path}${sep}data';
    Directory(dataDir).createSync();

    final legacyRoot = '$install${sep}installed$sep整合包A';
    File('$dataDir${sep}launcher.json').writeAsStringSync(
      jsonEncode({
        'minecraftDir': install,
        'legacyVersionsMerged': true, // 上一版已搬过 versions
        'username': 'Steve',
        'gameLibrary': [
          {
            'key': 'stale',
            'root': legacyRoot,
            'id': '1.20.1',
            'displayName': '整合包A',
            'mcVersion': '1.20.1',
            'loader': 'forge',
            'modsCount': 1,
            'launchable': true,
            'isolated': true,
            'isStar': false,
            'hidden': false,
          },
        ],
      }),
    );

    final r = migrateLegacyVersionsOnStartup(
      dataDir: dataDir,
      installDir: install,
      newRoot: root,
    );
    expect(r.moved, 1, reason: detail(r));
    expect(r.failed, 0, reason: detail(r));

    final saved = jsonDecode(
      File('$dataDir${sep}launcher.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(saved['legacyInstalledMerged'], isTrue);

    // 旧路径条目已清掉，新位置有一条可启动的包条目。
    final lib = (saved['gameLibrary'] as List).cast<Map<String, dynamic>>();
    final expectRoot = '$root${sep}versions$sep整合包A'
        .replaceAll('\\', '/')
        .toLowerCase();
    expect(
      lib.any(
        (e) =>
            (e['root'] as String).replaceAll('\\', '/').toLowerCase() ==
            expectRoot,
      ),
      isTrue,
      reason: '搬完的包必须能出现在版本管理里',
    );
    expect(
      lib.any((e) => e['key'] == 'stale'),
      isFalse,
      reason: '指向旧路径的失效条目应被清掉',
    );
    final fresh = lib.firstWhere(
      (e) =>
          (e['root'] as String).replaceAll('\\', '/').toLowerCase() ==
          expectRoot,
    );
    expect(fresh['id'], '1.20.1');
    expect(fresh['displayFolder'], '整合包A');
    expect(fresh['mcVersion'], '1.20.1');
    // launchable 取决于包内 jar / libraries 是否齐全，假包不检查这一项。

    // 幂等：第二次什么都不做。
    final again = migrateLegacyVersionsOnStartup(
      dataDir: dataDir,
      installDir: install,
      newRoot: root,
    );
    expect(again.moved + again.skipped + again.failed, 0);
  });

  test('启动迁移：旧标记已置位的用户仍会把 .minecraft/installed 并进 versions', () {
    makePack(root, '旧包', sub: 'installed');
    final dataDir = '${tmp.path}${sep}data2';
    Directory(dataDir).createSync();
    File('$dataDir${sep}launcher.json').writeAsStringSync(
      jsonEncode({
        'minecraftDir': root,
        'legacyVersionsMerged': true,
        'legacyInstalledMerged': true, // 1.7.6 已跑过上一代迁移
        'username': 'Steve',
        'gameLibrary': [],
      }),
    );

    final r = migrateLegacyVersionsOnStartup(
      dataDir: dataDir,
      installDir: install,
      newRoot: root,
    );
    expect(r.moved, 1, reason: detail(r));
    expect(r.failed, 0, reason: detail(r));
    expect(
      File(
        '$root${sep}versions$sep旧包${sep}versions${sep}1.20.1'
        '${sep}1.20.1.json',
      ).existsSync(),
      isTrue,
    );
    final saved = jsonDecode(
      File('$dataDir${sep}launcher.json').readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(saved['legacyInstalledToVersionsMerged'], isTrue);
  });
}
