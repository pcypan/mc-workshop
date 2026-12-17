// 安装分发回归：识别层认五种清单，安装执行层必须跟着认五种，
// 不能出现「预览页识别正确、点安装报未识别」的割裂。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart' show installModpack;
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';
import 'package:test/test.dart';

List<int> _zip(Map<String, String> entries) {
  final archive = Archive();
  for (final e in entries.entries) {
    final bytes = utf8.encode(e.value);
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  return ZipEncoder().encode(archive);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('pack_dispatch'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String pack(String name, Map<String, String> entries) {
    final p = '${tmp.path}${Platform.pathSeparator}$name';
    File(p).writeAsBytesSync(_zip(entries));
    return p;
  }

  String targetDir(String name) {
    final dir = Directory('${tmp.path}${Platform.pathSeparator}$name')
      ..createSync(recursive: true);
    return dir.path;
  }

  group('resolvePackManifest', () {
    test('双清单包按优先级取 mcbbs.packmeta', () {
      final hit = resolvePackManifest(['manifest.json', 'mcbbs.packmeta']);
      expect(hit?.kind, ModpackKind.mcbbs);
      expect(hit?.entryName, 'mcbbs.packmeta');
      expect(hit?.prefix, '');
    });

    test('一级目录里的清单也能认，并带出前缀', () {
      final hit = resolvePackManifest(['MyPack/mcbbs.packmeta']);
      expect(hit?.kind, ModpackKind.mcbbs);
      expect(hit?.prefix, 'MyPack/');
    });

    test('overrides 里的同名 manifest.json 不算清单', () {
      final hit = resolvePackManifest(['overrides/manifest.json']);
      expect(hit, isNull);
    });

    test('mmc-pack.json 优先于 manifest.json', () {
      final hit = resolvePackManifest(['manifest.json', 'mmc-pack.json']);
      expect(hit?.kind, ModpackKind.mmc);
    });

    test('没有任何清单返回 null', () {
      expect(resolvePackManifest(['mods/jei.jar', 'config/a.txt']), isNull);
    });
  });

  group('parseMcbbsAddonId', () {
    test('纯 projectID:fileID', () {
      expect(parseMcbbsAddonId('238222:4576555'), (238222, 4576555));
    });

    test('带平台前缀', () {
      expect(parseMcbbsAddonId('curseforge:238222:4576555'),
          (238222, 4576555));
    });

    test('加载器/游戏条目不算 Mod 引用', () {
      expect(parseMcbbsAddonId('forge'), isNull);
      expect(parseMcbbsAddonId('game'), isNull);
      expect(isMcbbsLoaderOrGameAddon('forge'), isTrue);
      expect(isMcbbsLoaderOrGameAddon('fabric-loader'), isTrue);
      expect(isMcbbsLoaderOrGameAddon('238222:4576555'), isFalse);
    });
  });

  group('识别层元信息', () {
    test('mcbbs 的 modCount 以 addons 的远端条目为准', () {
      final meta = jsonEncode({
        'name': 'TheFool',
        'addons': [
          {'id': 'game', 'version': '1.20.1'},
          {'id': 'forge', 'version': '47.3.12'},
          {'id': '238222:4576555'},
          {'id': '306770:1'},
        ],
        'files': [
          {'path': 'config/a.txt'},
        ],
      });
      final info = detectModpack(pack('count.zip', {'mcbbs.packmeta': meta}));
      expect(info.kind, ModpackKind.mcbbs);
      expect(info.modCount, 2, reason: 'game/forge 不该算进 Mod 数');
    });
  });

  group('installModpack 分发', () {
    test('纯 mcbbs.packmeta（无 manifest.json）能装，只复制包内内容', () async {
      final meta = jsonEncode({
        'name': '纯packmeta包',
        'addons': [
          {'id': 'game', 'version': '1.20.1'},
          {'id': 'forge', 'version': '47.3.12'},
        ],
      });
      final p = pack('only_meta.zip', {
        'mcbbs.packmeta': meta,
        'overrides/config/a.txt': 'hello',
      });
      final mc = targetDir('inst_meta');
      final (count, name) = await installModpack(
        p,
        mc,
        requireVersion: false,
      );
      expect(name, '纯packmeta包');
      expect(count, greaterThanOrEqualTo(1));
      final copied =
          File('$mc${Platform.pathSeparator}config${Platform.pathSeparator}a.txt');
      expect(copied.existsSync(), isTrue, reason: 'overrides 内容应被复制进实例根');
      expect(copied.readAsStringSync(), 'hello');
    });

    test('一级目录里的 mcbbs.packmeta 也能装，内容按同级前缀剥掉', () async {
      final meta = jsonEncode({
        'name': '套了一层目录',
        'addons': [
          {'id': 'game', 'version': '1.20.1'},
        ],
      });
      final p = pack('nested.zip', {
        'MyPack/mcbbs.packmeta': meta,
        'MyPack/overrides/mods/demo.jar': 'jar',
      });
      final mc = targetDir('inst_nested');
      await installModpack(p, mc, requireVersion: false);
      expect(
        File('$mc${Platform.pathSeparator}mods${Platform.pathSeparator}demo.jar')
            .existsSync(),
        isTrue,
        reason: '不能把 MyPack/ 前缀铺进实例根',
      );
    });

    test('平铺的 mcbbs 包（mods 直接在根）也要落盘', () async {
      final meta = jsonEncode({
        'name': '平铺包',
        'addons': [
          {'id': 'game', 'version': '1.20.1'},
        ],
      });
      final p = pack('flat.zip', {
        'mcbbs.packmeta': meta,
        'mods/demo.jar': 'jar',
        'config/x.txt': 'cfg',
        // 杂物不该被铺进实例根
        '说明.txt': 'readme',
        'screenshots/a.png': 'img',
      });
      final mc = targetDir('inst_flat');
      await installModpack(p, mc, requireVersion: false);
      expect(
        File('$mc${Platform.pathSeparator}mods${Platform.pathSeparator}demo.jar')
            .existsSync(),
        isTrue,
      );
      expect(
        File('$mc${Platform.pathSeparator}config${Platform.pathSeparator}x.txt')
            .existsSync(),
        isTrue,
      );
      expect(
        File('$mc${Platform.pathSeparator}screenshots').existsSync(),
        isFalse,
        reason: '非内容目录不该铺进实例根',
      );
    });

    test('HMCL modpack.json 只复制内容，不再要求 CF / mrpack 清单', () async {
      final p = pack('hmcl.zip', {
        'modpack.json': jsonEncode({
          'name': 'HMCL包',
          'version': {'id': '1.20.1-forge-47.2.0'},
        }),
        'overrides/config/b.txt': 'hmcl',
        'overrides/mods/x.jar': 'jar',
      });
      final mc = targetDir('inst_hmcl');
      final (count, name) = await installModpack(p, mc, requireVersion: false);
      expect(name, 'HMCL包');
      expect(count, 2);
      expect(
        File('$mc${Platform.pathSeparator}mods${Platform.pathSeparator}x.jar')
            .existsSync(),
        isTrue,
      );
    });

    test('MultiMC mmc-pack.json 走复制分支，零内容时明确报错', () async {
      final p = pack('mmc_empty.zip', {
        'mmc-pack.json': jsonEncode({
          'components': [
            {'uid': 'net.minecraft', 'version': '1.20.1'},
          ],
        }),
      });
      final mc = targetDir('inst_mmc');
      await expectLater(
        installModpack(p, mc, requireVersion: false),
        throwsA(predicate((e) => '$e'.contains('没有可安装的内容'))),
      );
    });

    test('完全没清单时给出五种格式的提示', () async {
      final p = pack('bare.zip', {'config/a.txt': 'x'});
      final mc = targetDir('inst_bare');
      await expectLater(
        installModpack(p, mc, requireVersion: false),
        throwsA(predicate((e) =>
            '$e'.contains('mcbbs.packmeta') && '$e'.contains('mmc-pack.json'))),
      );
    });
  });

  group('readPackRequirement 与安装分发口径一致', () {
    test('一级目录 mcbbs.packmeta 两边都认', () {
      final meta = jsonEncode({
        'name': '套目录',
        'addons': [
          {'id': 'game', 'version': '1.20.1'},
        ],
      });
      final p = pack('req_nested.zip', {'MyPack/mcbbs.packmeta': meta});
      final req = readPackRequirement(p);
      expect(req.mcVersion, '1.20.1');
      final info = detectModpack(p);
      expect(info.kind, ModpackKind.mcbbs);
      expect(info.mcVersion, '1.20.1');
    });
  });
}
