/// 自包含整合包安装的核心决策逻辑回归：
/// - 解析 Modrinth / CurseForge 依赖（含加载器小版本）
/// - 包名安全化（防非法目录名 / zip-slip）
/// - 「完全相同版本」匹配（MC + 加载器版本都要一致）
/// - 游戏根整棵复制（`versions/<id>` + libraries + assets）
/// - 整合包自带游戏根解压优先
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

void _writeZip(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  File(path).writeAsBytesSync(ZipEncoder().encode(archive));
}

void main() {
  late Directory tmp;
  late String sep;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('selfcontained');
    sep = Platform.pathSeparator;
  });
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String mrpack({
    required String name,
    required String mc,
    Map<String, dynamic>? extraDeps,
    bool bundled = false,
  }) {
    final p = '${tmp.path}${sep}pack-${DateTime.now().microsecondsSinceEpoch}.mrpack';
    final deps = <String, dynamic>{'minecraft': mc, ...?extraDeps};
    final entries = <String, List<int>>{
      'modrinth.index.json': utf8.encode(jsonEncode({
        'name': name,
        'dependencies': deps,
        'files': <dynamic>[],
      })),
    };
    if (bundled) {
      // 模拟自带 versions/1.20.1-neoforge/1.20.1-neoforge.json + jar
      entries['versions/1.20.1-neoforge/1.20.1-neoforge.json'] =
          utf8.encode('{"id":"1.20.1-neoforge"}');
      entries['versions/1.20.1-neoforge/1.20.1-neoforge.jar'] = [1, 2, 3];
    }
    _writeZip(p, entries);
    return p;
  }

  /// PCL/HMCL 完整包：无 modrinth/manifest 清单，版本信息藏在
  /// `.minecraft/versions/<名字>/<名字>.json` 的 libraries 里。
  String fullPack() {
    final p = '${tmp.path}$sep沉浸战斗v4.1完整包.zip';
    final top = '沉浸战斗v4.1完整包/.minecraft';
    final ver = '$top/versions/Immersive Fight 4.1';
    _writeZip(p, {
      '$ver/Immersive Fight 4.1.json': utf8.encode(jsonEncode({
        'id': 'Immersive Fight 4.1',
        'type': 'release',
        'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
        'assets': '5',
        'libraries': [
          {'name': 'net.minecraftforge:forge:1.20.1-47.4.6'},
        ],
      })),
      '$ver/Immersive Fight 4.1.jar': [1, 2, 3],
      '$ver/mods/a.jar': [4],
      '$top/libraries/cpw/mods/bootstraplauncher/1.1.2/x.jar': [5],
    });
    return p;
  }

  group('readPackRequirement', () {
    test('解析 Modrinth 的 MC 版本与 NeoForge 小版本', () {
      final p = mrpack(
        name: 'ATM10',
        mc: '1.21.1',
        extraDeps: {'neoforge': '21.1.230'},
      );
      final req = readPackRequirement(p);
      expect(req.name, 'ATM10');
      expect(req.mcVersion, '1.21.1');
      expect(req.loader, 'neoforge');
      expect(req.loaderVersion, '21.1.230');
      expect(req.bundled, isFalse);
    });

    test('解析 Modrinth 官方 fabric-loader / quilt-loader 键名', () {
      final fabric = mrpack(
        name: 'FPS Pack',
        mc: '26.1.1',
        extraDeps: {'fabric-loader': '0.18.4'},
      );
      final req = readPackRequirement(fabric);
      expect(req.mcVersion, '26.1.1');
      expect(req.loader, 'fabric');
      expect(req.loaderVersion, '0.18.4');

      final quilt = mrpack(
        name: 'Quilt Pack',
        mc: '1.20.4',
        extraDeps: {'quilt-loader': '0.26.4'},
      );
      final qreq = readPackRequirement(quilt);
      expect(qreq.loader, 'quilt');
      expect(qreq.loaderVersion, '0.26.4');
    });

    test('识别整合包自带的 versions 树', () {
      final p = mrpack(
        name: '懒人包',
        mc: '1.20.1',
        extraDeps: {'forge': '47.2.0'},
        bundled: true,
      );
      final req = readPackRequirement(p);
      expect(req.bundled, isTrue);
      expect(req.loader, 'forge');
      expect(req.loaderVersion, '47.2.0');
    });

    test('解析 CurseForge manifest 的 modLoaders', () {
      final p = '${tmp.path}${sep}cf.zip';
      _writeZip(p, {
        'manifest.json': utf8.encode(jsonEncode({
          'name': 'CF Pack',
          'minecraft': {
            'version': '1.20.1',
            'modLoaders': [
              {'id': 'neoforge-47.1.3', 'primary': true},
            ],
          },
        })),
      });
      final req = readPackRequirement(p);
      expect(req.name, 'CF Pack');
      expect(req.mcVersion, '1.20.1');
      expect(req.loader, 'neoforge');
      expect(req.loaderVersion, '47.1.3');
    });

    test('识别一级目录下的 MCBBS packmeta 与 Forge 版本', () {
      final p = '${tmp.path}${sep}mcbbs.zip';
      _writeZip(p, {
        'pack/mcbbs.packmeta': utf8.encode(jsonEncode({
          'manifest': {'name': 'MCBBS Pack', 'mcVersion': '1.12.2'},
          'launchInfo': {'loader': 'forge-14.23.5.2855'},
        })),
      });
      final req = readPackRequirement(p);
      expect(req.name, 'MCBBS Pack');
      expect(req.mcVersion, '1.12.2');
      expect(req.loader, 'forge');
      expect(req.loaderVersion, '14.23.5.2855');
    });

    test('识别 MultiMC / Prism 的 mmc-pack.json 组件', () {
      final p = '${tmp.path}${sep}mmc.zip';
      _writeZip(p, {
        'mmc-pack.json': utf8.encode(jsonEncode({
          'components': [
            {'uid': 'net.minecraft', 'version': '1.20.1'},
            {'uid': 'net.fabricmc.fabric-loader', 'version': '0.14.21'},
          ],
        })),
      });
      final req = readPackRequirement(p);
      expect(req.mcVersion, '1.20.1');
      expect(req.loader, 'fabric');
      expect(req.loaderVersion, '0.14.21');
    });

    test('识别 PCL/HMCL 完整包（无清单，.minecraft 版本 json）', () {
      final req = readPackRequirement(fullPack());
      expect(req.mcVersion, '1.20.1');
      expect(req.loader, 'forge');
      expect(req.loaderVersion, '47.4.6');
      expect(req.bundled, isTrue);
      expect(req.fullPack, isTrue);
      expect(req.name, '沉浸战斗v4.1完整包');
    });

    test('版本识别不被 versions/<id>/config/*.json 干扰', () {
      // 实测懒人包 3125 个版本目录下的 json 里，mod 配置文件先于真正版本
      // json 入包，且内容含 `1.20.1` 却无 forge 版本串。旧逻辑先命中它，
      // 解析出空 loader，导致安装误判为需要重新准备游戏环境。
      final p = '${tmp.path}${sep}fullpack-config-noise.zip';
      final top = '沉浸战斗v4.1完整包/.minecraft';
      final ver = '$top/versions/Immersive Fight 4.1';
      _writeZip(p, {
        '$ver/config/immersive_optimization.json': utf8.encode(
          '{"options":{"gameVersion":"1.20.1"}}',
        ),
        '$ver/Immersive Fight 4.1.json': utf8.encode(jsonEncode({
          'id': 'Immersive Fight 4.1',
          'type': 'release',
          'libraries': [
            {'name': 'net.minecraftforge:forge:1.20.1-47.4.6'},
          ],
        })),
      });
      final req = readPackRequirement(p);
      expect(req.mcVersion, '1.20.1');
      expect(req.loader, 'forge');
      expect(req.loaderVersion, '47.4.6');
      expect(req.fullPack, isTrue);
    });

    test('识别 HMCL modpack.json 并从版本 id 提取 Forge', () {
      final p = '${tmp.path}${sep}hmcl.zip';
      _writeZip(p, {
        'modpack.json': utf8.encode(jsonEncode({
          'name': 'HMCL Pack',
          'minecraft': '1.16.5',
          'version': {'id': '1.16.5-forge-36.2.39'},
        })),
      });
      final req = readPackRequirement(p);
      expect(req.name, 'HMCL Pack');
      expect(req.mcVersion, '1.16.5');
      expect(req.loader, 'forge');
      expect(req.loaderVersion, '36.2.39');
    });
  });

  group('safePackFolderName', () {
    test('去掉非法字符并拒绝 Windows 保留名', () {
      expect(safePackFolderName('My:Pack/Name'), 'My_Pack_Name');
      expect(safePackFolderName('CON'), '_CON');
      expect(safePackFolderName('   '), 'modpack');
    });
  });

  group('findExactInstance', () {
    Directory makeGameRoot({
      required String dir,
      required String versionId,
      required String mcVersion,
      required String loaderVersion,
    }) {
      final root = Directory(dir);
      final idDir = Directory(
        '${root.path}${sep}versions$sep$versionId',
      )..createSync(recursive: true);
      // NeoForge 的 loader 版本从 net.neoforged:neoforge:<ver> 坐标取。
      File('${idDir.path}$sep$versionId.json').writeAsStringSync(jsonEncode({
        'id': versionId,
        'clientVersion': mcVersion,
        'mainClass': 'net.minecraft.client.main.Main',
        'assets': '1.21',
        'libraries': [
          {'name': 'net.neoforged:neoforge:$loaderVersion'},
        ],
      }));
      File('${idDir.path}$sep$versionId.jar').writeAsBytesSync([1, 2, 3]);
      Directory('${root.path}${sep}libraries').createSync(recursive: true);
      Directory('${root.path}${sep}assets${sep}indexes').createSync(recursive: true);
      File('${root.path}${sep}assets${sep}indexes${sep}1.21.json')
          .writeAsStringSync('{}');
      return root;
    }

    test('MC 版本与加载器版本完全一致时命中', () {
      final game = makeGameRoot(
        dir: '${tmp.path}${sep}game',
        versionId: '1.21.1-neoforge-21.1.230',
        mcVersion: '1.21.1',
        loaderVersion: '21.1.230',
      );
      final req = PackRequirement(
        name: 'x',
        mcVersion: '1.21.1',
        loader: 'neoforge',
        loaderVersion: '21.1.230',
        bundled: false,
      );
      final found = findExactInstance([game.path], req);
      expect(found, isNotNull);
      expect(found!.id, '1.21.1-neoforge-21.1.230');
    });

    test('加载器小版本不同不应命中（避免串包）', () {
      final game = makeGameRoot(
        dir: '${tmp.path}${sep}game2',
        versionId: '1.21.1-neoforge-21.1.172',
        mcVersion: '1.21.1',
        loaderVersion: '21.1.172',
      );
      final req = PackRequirement(
        name: 'x',
        mcVersion: '1.21.1',
        loader: 'neoforge',
        loaderVersion: '21.1.230',
        bundled: false,
      );
      final found = findExactInstance([game.path], req);
      // 本地是 21.1.172，整合包要 21.1.230 —— 必须不命中，走重新下载。
      expect(found, isNull);
    });

    test('MC 版本不同不应命中', () {
      final game = makeGameRoot(
        dir: '${tmp.path}${sep}game3',
        versionId: '1.20.1-neoforge-21.1.230',
        mcVersion: '1.20.1',
        loaderVersion: '21.1.230',
      );
      final req = PackRequirement(
        name: 'x',
        mcVersion: '1.21.1',
        loader: 'neoforge',
        loaderVersion: '21.1.230',
        bundled: false,
      );
      expect(findExactInstance([game.path], req), isNull);
    });
  });

  group('copyGameRoot', () {
    test('把源游戏根的 versions/libraries/assets 复制进目标', () {
      final src = '${tmp.path}${sep}src';
      final dst = '${tmp.path}${sep}dst';
      for (final rel in [
        'versions/1.20.1/1.20.1.json',
        'versions/1.20.1/1.20.1.jar',
        'libraries/org/foo/bar.jar',
        'assets/indexes/1.20.json',
      ]) {
        final f = File('$src$sep' '${rel.replaceAll('/', sep)}');
        f.parent.createSync(recursive: true);
        f.writeAsBytesSync([1, 2, 3, 4]);
      }
      final n = copyGameRoot(src, dst, '1.20.1');
      expect(n, 4);
      for (final rel in [
        'versions/1.20.1/1.20.1.json',
        'libraries/org/foo/bar.jar',
        'assets/indexes/1.20.json',
      ]) {
        expect(File('$dst$sep' '${rel.replaceAll('/', sep)}').existsSync(), isTrue);
      }
    });

    test('已存在且大小相同的文件不重复复制', () {
      final src = '${tmp.path}${sep}src2';
      final dst = '${tmp.path}${sep}dst2';
      final sf = File('$src${sep}libraries${sep}a.jar')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([1, 2, 3]);
      final df = File('$dst${sep}libraries${sep}a.jar')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([9, 8, 7]);
      // 大小相同（3 字节）→ 跳过，目标保持原内容
      final n = copyGameRoot(src, dst, 'no-such-version');
      expect(n, 0);
      expect(df.readAsBytesSync(), [9, 8, 7]);
      expect(sf.existsSync(), isTrue);
    });

    // 回归：这两个复制动辄几千个文件、几百 MB，同步跑会把主线程占满好几分钟
    // （实测「必要依赖」阶段 8 分钟无日志、界面无响应）。安装链路改用
    // isolate 包装后，结果必须与同步版本完全一致。
    test('isolate 包装结果与同步版一致（copyGameRoot）', () async {
      final src = '${tmp.path}${sep}iso-src';
      final dst = '${tmp.path}${sep}iso-dst';
      for (final rel in [
        'versions/1.20.1/1.20.1.json',
        'versions/1.20.1/1.20.1.jar',
        'libraries/org/foo/bar.jar',
        'assets/indexes/1.20.json',
      ]) {
        final f = File('$src$sep' '${rel.replaceAll('/', sep)}');
        f.parent.createSync(recursive: true);
        f.writeAsBytesSync([1, 2, 3, 4]);
      }
      final n = await copyGameRootInIsolate(src, dst, '1.20.1');
      expect(n, 4);
      for (final rel in [
        'versions/1.20.1/1.20.1.json',
        'libraries/org/foo/bar.jar',
        'assets/indexes/1.20.json',
      ]) {
        expect(
          File('$dst$sep' '${rel.replaceAll('/', sep)}').existsSync(),
          isTrue,
        );
      }
    });

    test('isolate 包装结果与同步版一致（copySharedVanillaRoot）', () async {
      final src = '${tmp.path}${sep}iso2-src';
      final dst = '${tmp.path}${sep}iso2-dst';
      for (final rel in [
        'libraries/org/foo/bar.jar',
        'assets/indexes/1.20.json',
        'assets/objects/ab/abcdef',
        'versions/1.20.1/1.20.1.jar',
        // 加载器自己的版本目录不该被搬。
        'versions/1.20.1-forge-47.4.6/1.20.1-forge-47.4.6.json',
      ]) {
        final f = File('$src$sep' '${rel.replaceAll('/', sep)}');
        f.parent.createSync(recursive: true);
        f.writeAsBytesSync([5, 6, 7]);
      }
      final n = await copySharedVanillaRootInIsolate(src, dst, '1.20.1');
      expect(n, 4);
      expect(
        File('$dst$sep' 'libraries${sep}org${sep}foo${sep}bar.jar').existsSync(),
        isTrue,
      );
      expect(
        File('$dst$sep' 'assets${sep}objects${sep}ab${sep}abcdef').existsSync(),
        isTrue,
      );
      expect(
        File('$dst$sep' 'versions${sep}1.20.1${sep}1.20.1.jar').existsSync(),
        isTrue,
      );
      expect(
        Directory('$dst$sep' 'versions${sep}1.20.1-forge-47.4.6').existsSync(),
        isFalse,
      );
    });
  });

  // 回归：同一页「一键汉化」刚把原版补下到安装根，安装整合包时又整套重下。
  // 根因是安装只在 store.minecraftDir / 游戏库里找同版本实例，安装根自己
  // 不在搜索源里；且加载器小版本差一位时连 libraries/assets 也一并重下。
  group('复用本机原版资源（避免重复下载）', () {
    Directory makeRoot({
      required String dir,
      required String versionId,
      required String mcVersion,
      required String loader,
    }) {
      final root = Directory(dir);
      final idDir = Directory('${root.path}${sep}versions$sep$versionId')
        ..createSync(recursive: true);
      File('${idDir.path}$sep$versionId.json').writeAsStringSync(jsonEncode({
        'id': versionId,
        'clientVersion': mcVersion,
        'mainClass': 'net.minecraft.client.main.Main',
        'assets': '5',
        'libraries': [
          {'name': loader},
        ],
      }));
      File('${idDir.path}$sep$versionId.jar').writeAsBytesSync([1, 2, 3]);
      // 真实加载器实例通过 inheritsFrom 指向原版目录，client.jar 在原版版本里。
      if (mcVersion.isNotEmpty && mcVersion != versionId) {
        final baseDir = Directory('${root.path}${sep}versions$sep$mcVersion')
          ..createSync(recursive: true);
        File('${baseDir.path}$sep$mcVersion.json').writeAsStringSync(
          jsonEncode({'id': mcVersion, 'assets': '5'}),
        );
        File('${baseDir.path}$sep$mcVersion.jar').writeAsBytesSync([9, 9]);
      }
      File('${root.path}${sep}libraries${sep}org${sep}foo.jar')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([7, 7, 7]);
      File('${root.path}${sep}assets${sep}indexes${sep}5.json')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{}');
      File('${root.path}${sep}assets${sep}objects${sep}ab${sep}abcdef')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([4, 5, 6]);
      return root;
    }

    test('加载器小版本不同也能找到同 MC 版本的实例', () {
      final game = makeRoot(
        dir: '${tmp.path}${sep}reuse-game',
        versionId: '1.20.1-forge-47.4.6',
        mcVersion: '1.20.1',
        loader: 'net.minecraftforge:forge:47.4.6',
      );
      expect(findSameMcInstance([game.path], '1.20.1'), isNotNull);
      // 版本不同则仍返回 null，不能把别的 MC 版本当成可复用。
      expect(findSameMcInstance([game.path], '1.21.1'), isNull);
    });

    test('只搬共享资源，不带进异版本加载器目录', () {
      final src = makeRoot(
        dir: '${tmp.path}${sep}reuse-src',
        versionId: '1.20.1-forge-47.4.6',
        mcVersion: '1.20.1',
        loader: 'net.minecraftforge:forge:47.4.6',
      ).path;
      final dst = '${tmp.path}${sep}reuse-dst';
      final copied = copySharedVanillaRoot(src, dst, '1.20.1');
      expect(copied, greaterThan(0));
      expect(File('$dst$sep' 'libraries${sep}org${sep}foo.jar').existsSync(), isTrue);
      expect(File('$dst$sep' 'assets${sep}objects${sep}ab${sep}abcdef').existsSync(),
          isTrue);
      // 原版 client.jar 一并复制（内容与加载器无关）
      expect(File('$dst$sep' 'versions${sep}1.20.1${sep}1.20.1.jar').existsSync(),
          isTrue);
      // 加载器自己的版本目录不搬：它会由 installForgeLike 重新生成。
      expect(
        Directory('$dst$sep' 'versions${sep}1.20.1-forge-47.4.6').existsSync(),
        isFalse,
      );
      // 再跑一次：文件都在，不应重复复制。
      expect(copySharedVanillaRoot(src, dst, '1.20.1'), 0);
    });

    test('findExactInstance 识别带 MC 前缀的 Forge 加载器版本', () {
      final game = makeRoot(
        dir: '${tmp.path}${sep}exact-game',
        versionId: '1.20.1-forge-47.4.6',
        mcVersion: '1.20.1',
        loader: 'net.minecraftforge:forge:47.4.6',
      );
      const req = PackRequirement(
        name: 'Pack',
        mcVersion: '1.20.1',
        loader: 'forge',
        loaderVersion: '47.4.6',
        bundled: false,
      );
      expect(findExactInstance([game.path], req), isNotNull);
      // 加载器小版本不同仍不能当作「完全相同」。
      const other = PackRequirement(
        name: 'Pack',
        mcVersion: '1.20.1',
        loader: 'forge',
        loaderVersion: '47.4.0',
        bundled: false,
      );
      expect(findExactInstance([game.path], other), isNull);
    });

    test('自包含整合包不可启动时，仍能从包根复用 assets/libraries', () {
      final mcRoot = Directory('${tmp.path}${sep}mc')..createSync();
      final packRoot =
          Directory('${mcRoot.path}${sep}versions${sep}SelfPack')
            ..createSync(recursive: true);
      final id = '1.20.1-forge-47.4.6';
      final idDir = Directory('${packRoot.path}${sep}versions$sep$id')
        ..createSync(recursive: true);
      // 故意不写 client.jar：实例体检判为不可启动（PCL 完整包常见）。
      File('${idDir.path}$sep$id.json').writeAsStringSync(jsonEncode({
        'id': id,
        'clientVersion': '1.20.1',
        'mainClass': 'net.minecraft.client.main.Main',
        'assets': '5',
        'libraries': [
          {'name': 'net.minecraftforge:forge:47.4.6'},
        ],
      }));
      File('${packRoot.path}${sep}libraries${sep}org${sep}foo.jar')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([7]);
      File('${packRoot.path}${sep}assets${sep}indexes${sep}5.json')
        ..parent.createSync(recursive: true)
        ..writeAsStringSync('{}');

      expect(findSameMcInstance([mcRoot.path], '1.20.1'), isNull);
      expect(findSharedVanillaRoot([mcRoot.path], '1.20.1'), packRoot.path);
      final src = findReusableVanillaSource([mcRoot.path], '1.20.1');
      expect(src?.root, packRoot.path);
      expect(src?.label, 'SelfPack');
    });

    test('整棵复制继承型版本时同时复制父版本目录（原版 client.jar）', () {
      final srcRoot = Directory('${tmp.path}${sep}inherit-src')
        ..createSync(recursive: true);
      final loaderId = '1.20.1-forge-47.4.6';
      final loaderDir =
          Directory('${srcRoot.path}${sep}versions$sep$loaderId')
            ..createSync(recursive: true);
      File('${loaderDir.path}$sep$loaderId.json').writeAsStringSync(jsonEncode({
        'id': loaderId,
        'inheritsFrom': '1.20.1',
        'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
      }));
      final parentDir =
          Directory('${srcRoot.path}${sep}versions${sep}1.20.1')
            ..createSync(recursive: true);
      File('${parentDir.path}${sep}1.20.1.json')
          .writeAsStringSync('{"id":"1.20.1"}');
      File('${parentDir.path}${sep}1.20.1.jar').writeAsBytesSync([1, 2, 3]);
      File('${srcRoot.path}${sep}libraries${sep}foo.jar')
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync([4]);

      final dstRoot = '${tmp.path}${sep}inherit-dst';
      final n = copyGameRoot(srcRoot.path, dstRoot, loaderId);
      expect(n, greaterThanOrEqualTo(3));
      expect(
        File('$dstRoot${sep}versions${sep}1.20.1${sep}1.20.1.jar').existsSync(),
        isTrue,
      );
      expect(
        File('$dstRoot${sep}versions$sep$loaderId$sep$loaderId.json')
            .existsSync(),
        isTrue,
      );
    });
  });

  group('extractBundledGameRoot', () {
    test('完整包 .minecraft/versions 映射到目标 versions 而不是原样保留前缀', () {
      final dst = '${tmp.path}${sep}full-dst';
      final written = extractBundledGameRoot(fullPack(), dst);
      expect(written, greaterThan(0));
      expect(
        File('$dst${sep}versions${sep}Immersive Fight 4.1'
                '${sep}Immersive Fight 4.1.json')
            .existsSync(),
        isTrue,
      );
    });
    test('只解压 versions/libraries/assets，跳过 mods/config', () {
      final p = '${tmp.path}${sep}lazy.zip';
      _writeZip(p, {
        'versions/1.20.1/1.20.1.json': utf8.encode('{}'),
        'libraries/a.jar': [1, 2],
        'assets/indexes/1.20.json': utf8.encode('{}'),
        'mods/foo.jar': [3, 4],
        'config/foo.cfg': utf8.encode('x'),
      });
      final dst = '${tmp.path}${sep}lazyout';
      final n = extractBundledGameRoot(p, dst);
      expect(n, 3);
      expect(File('$dst${sep}versions${sep}1.20.1${sep}1.20.1.json').existsSync(), isTrue);
      expect(File('$dst${sep}mods${sep}foo.jar').existsSync(), isFalse);
      expect(File('$dst${sep}config${sep}foo.cfg').existsSync(), isFalse);
    });
  });

  group('installFullPackClientFiles', () {
    test('版本隔离的完整包：versions/<id>/mods 与 config 要跟着装进去', () {
      final p = '${tmp.path}${sep}isolated.zip';
      const id = 'Immersive Fight 4.1';
      _writeZip(p, {
        '包名/.minecraft/versions/$id/$id.json': utf8.encode('{}'),
        '包名/.minecraft/versions/$id/mods/a.jar': [1, 2],
        '包名/.minecraft/versions/$id/config/b.toml': utf8.encode('x'),
        '包名/.minecraft/mods/shared.jar': [3],
      });
      final dst = '${tmp.path}${sep}isolatedout';
      final n = installFullPackClientFiles(p, dst);
      expect(n, 3);
      final inst = [dst, 'versions', id].join(sep);
      expect(File([inst, 'mods', 'a.jar'].join(sep)).existsSync(), isTrue);
      expect(File([inst, 'config', 'b.toml'].join(sep)).existsSync(), isTrue);
      // 版本本体 json 仍归 extractBundledGameRoot 管，这里不该重复写。
      expect(File([inst, '$id.json'].join(sep)).existsSync(), isFalse);
      expect(File([dst, 'mods', 'shared.jar'].join(sep)).existsSync(), isTrue);
    });
  });

  group('installRootProblem', () {
    test('versions 父目录是合法安装根（1.7.7 的包根布局）', () {
      final root = [tmp.path, '.minecraft', 'versions'].join(sep);
      Directory(root).createSync(recursive: true);
      expect(installRootProblem(root), isNull);
    });

    test('选成某个版本目录会被拦下', () {
      final root = [tmp.path, '.minecraft', 'versions', '1.20.1'].join(sep);
      Directory(root).createSync(recursive: true);
      File([root, '1.20.1.json'].join(sep)).writeAsStringSync('{}');
      expect(installRootProblem(root), contains('版本目录'));
    });

    test('选成已有整合包包根会被拦下', () {
      final root = [tmp.path, 'packs', '某个包'].join(sep);
      final inner = [root, 'versions', '1.20.1'].join(sep);
      Directory(inner).createSync(recursive: true);
      File([inner, '1.20.1.json'].join(sep)).writeAsStringSync('{}');
      expect(installRootProblem(root), contains('整合包'));
    });

    test('空路径直接报错', () {
      expect(installRootProblem('   '), isNotNull);
    });
  });

  group('包根清单 merge 写与存档来源标记', () {
    PackRequirement req(String v) => PackRequirement(
          name: '测试包',
          mcVersion: v,
          loader: 'forge',
          loaderVersion: '47.4.0',
          bundled: false,
        );

    test('writePackRequirement 不覆盖 savesImportedFrom（merge 写）', () {
      final pack = [tmp.path, 'pack'].join(sep);
      Directory(pack).createSync(recursive: true);
      writePackRequirement(pack, req('1.20.1'));
      markSavesImportedFrom(pack, r'D:\MC\.minecraft');
      // 重装：再次写清单，来源标记应保留。
      writePackRequirement(pack, req('1.20.1'));
      expect(readSavesImportedFrom(pack), r'D:\MC\.minecraft');
      final m = jsonDecode(File([pack, kPackRequirementFile].join(sep)).readAsStringSync()) as Map;
      expect(m['mcVersion'], '1.20.1');
      expect(m['name'], '测试包');
    });

    test('标记读取往返；空/损坏来源返回 null', () {
      final pack = [tmp.path, 'pack2'].join(sep);
      Directory(pack).createSync(recursive: true);
      expect(readSavesImportedFrom(pack), isNull);
      final someRoot = [tmp.path, 'game', '.minecraft'].join(sep);
      markSavesImportedFrom(pack, '  $someRoot  ');
      expect(readSavesImportedFrom(pack), someRoot);
      // 空白来源不写。
      final file = File([pack, kPackRequirementFile].join(sep));
      file.writeAsStringSync('{}');
      expect(markSavesImportedFrom(pack, '   '), isNull);
      expect(readSavesImportedFrom(pack), isNull);
      // 损坏 json 返回 null 不抛。
      file.writeAsStringSync('{bad json');
      expect(readSavesImportedFrom(pack), isNull);
    });
  });
}
