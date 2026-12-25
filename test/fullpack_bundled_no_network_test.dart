// 完整包自带环境时不应再联网下载：assets 字段留空的版本 json 按包内索引补齐；
// 1.12.2 老版本完整包能被识别为自带 Forge 环境；安装全程零网络请求。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

class _BlockHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    throw StateError('network hit blocked');
  }
}

Directory _tmp(String tag) {
  final d = Directory.systemTemp.createTempSync('mcw_$tag');
  addTearDown(() {
    try {
      d.deleteSync(recursive: true);
    } catch (_) {
      // Windows 上 isolate 释放文件句柄稍慢，清理失败不影响断言。
    }
  });
  return d;
}

String _writeZip(
  Directory dir,
  String name,
  Map<String, List<int>> files,
) {
  final archive = Archive();
  for (final e in files.entries) {
    archive.addFile(ArchiveFile.bytes(e.key, e.value));
  }
  final p = '${dir.path}${Platform.pathSeparator}$name.zip';
  File(p).writeAsBytesSync(ZipEncoder().encode(archive));
  return p;
}

void main() {
  test('normalizeBundledAssetIndexes：唯一索引与父版本继承都能补齐 assets', () {
    final base = _tmp('normassets');
    final sep = Platform.pathSeparator;
    final idx = File('${base.path}${sep}assets${sep}indexes${sep}5.json');
    idx.parent.createSync(recursive: true);
    idx.writeAsStringSync('{"objects":{}}');

    final fp = Directory('${base.path}${sep}versions${sep}FP')
      ..createSync(recursive: true);
    final fpJson = File('${fp.path}${sep}FP.json');
    fpJson.writeAsStringSync(jsonEncode({
      'id': 'FP',
      'clientVersion': '1.20.1',
      'libraries': <Object>[],
    }));
    expect(normalizeBundledAssetIndexes(base.path), 1);
    final fpBack = jsonDecode(fpJson.readAsStringSync()) as Map;
    expect(fpBack['assets'], '5');

    // 1.12.2：原版 json 声明 1.12，Forge 子版本靠 inheritsFrom 继承。
    final idx112 = File('${base.path}${sep}assets${sep}indexes${sep}1.12.json')
      ..writeAsStringSync('{"objects":{}}');
    expect(idx112.existsSync(), isTrue);
    final van = Directory('${base.path}${sep}versions${sep}1.12.2')
      ..createSync(recursive: true);
    File('${van.path}${sep}1.12.2.json').writeAsStringSync(jsonEncode({
      'id': '1.12.2',
      'assets': '1.12',
      'libraries': <Object>[],
    }));
    final forge = Directory(
      '${base.path}${sep}versions${sep}1.12.2-forge-14.23.5.2859',
    )..createSync(recursive: true);
    final forgeJson = File(
      '${forge.path}${sep}1.12.2-forge-14.23.5.2859.json',
    );
    forgeJson.writeAsStringSync(jsonEncode({
      'id': '1.12.2-forge-14.23.5.2859',
      'inheritsFrom': '1.12.2',
      'libraries': [
        {'name': 'net.minecraftforge:forge:1.12.2-14.23.5.2859'},
      ],
    }));
    expect(normalizeBundledAssetIndexes(base.path), 1);
    final forgeBack = jsonDecode(forgeJson.readAsStringSync()) as Map;
    expect(forgeBack['assets'], '1.12');
  });

  test('完整包版本 json 缺 assets 字段时，安装走自带环境且不联网', () async {
    final base = _tmp('fp_noassets');
    final pack = _writeZip(base, 'FP完整包', {
      '.minecraft/versions/FP/FP.json': utf8.encode(jsonEncode({
        'id': 'FP',
        'type': 'release',
        'clientVersion': '1.20.1',
        'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
        'libraries': [
          {'name': 'net.minecraftforge:fmlloader:1.20.1-47.4.6'},
        ],
      })),
      '.minecraft/versions/FP/FP.jar': [1, 2, 3],
      '.minecraft/libraries/x.jar': [1],
      '.minecraft/assets/indexes/5.json': utf8.encode('{"objects":{}}'),
      '.minecraft/mods/a.jar': [1, 2],
      '.minecraft/options.txt': utf8.encode('lang:zh_cn'),
    });
    final out = Directory('${base.path}${Platform.pathSeparator}out')
      ..createSync(recursive: true);
    final old = HttpOverrides.current;
    HttpOverrides.global = _BlockHttp();
    try {
      final result = await installSelfContainedModpack(
        pack,
        out.path,
        searchRoots: const [],
      );
      expect(result.source, GameRootSource.bundled);
      expect(result.fileCount, 2);
      final vJson = File(
        '${result.targetDir}${Platform.pathSeparator}versions'
        '${Platform.pathSeparator}FP${Platform.pathSeparator}FP.json',
      );
      final back = jsonDecode(vJson.readAsStringSync()) as Map;
      expect(back['assets'], '5');
      expect(
        File(
          '${result.targetDir}${Platform.pathSeparator}mods'
          '${Platform.pathSeparator}a.jar',
        ).existsSync(),
        isTrue,
      );
    } finally {
      HttpOverrides.global = old;
    }
  });

  test('1.12.2 完整包：识别自带 Forge 环境，安装不联网', () async {
    final base = _tmp('fp_1122');
    final versionJson = jsonEncode({
      'id': '1.12.2-forge-14.23.5.2859',
      'type': 'release',
      'inheritsFrom': '1.12.2',
      'mainClass': 'net.minecraft.launchwrapper.Launch',
      'libraries': [
        {'name': 'net.minecraftforge:forge:1.12.2-14.23.5.2859'},
      ],
    });
    final pack = _writeZip(base, 'Thaumcraft 6 Pack 1.0', {
      '.minecraft/versions/1.12.2/1.12.2.json': utf8.encode(jsonEncode({
        'id': '1.12.2',
        'type': 'release',
        'assets': '1.12',
        'jar': '1.12.2',
        'libraries': <Object>[],
      })),
      '.minecraft/versions/1.12.2/1.12.2.jar': [1, 2, 3],
      '.minecraft/versions/1.12.2-forge-14.23.5.2859/'
          '1.12.2-forge-14.23.5.2859.json': utf8.encode(versionJson),
      '.minecraft/libraries/x.jar': [1],
      '.minecraft/assets/indexes/1.12.json': utf8.encode('{"objects":{}}'),
      '.minecraft/mods/a.jar': [1, 2],
      '.minecraft/options.txt': utf8.encode('lang:zh_cn'),
    });

    final req = readPackRequirement(pack);
    expect(req.fullPack, isTrue);
    expect(req.bundled, isTrue);
    expect(req.mcVersion, '1.12.2');
    expect(req.loader, 'forge');
    expect(req.loaderVersion, '14.23.5.2859');

    final out = Directory('${base.path}${Platform.pathSeparator}out')
      ..createSync(recursive: true);
    final old = HttpOverrides.current;
    HttpOverrides.global = _BlockHttp();
    try {
      final result = await installSelfContainedModpack(
        pack,
        out.path,
        searchRoots: const [],
      );
      expect(result.source, GameRootSource.bundled);
    } finally {
      HttpOverrides.global = old;
    }
  });
}