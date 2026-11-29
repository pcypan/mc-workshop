/// Modrinth 上传包 / 分享包导出回归测试（纯 Dart，用临时目录）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/modpack.dart' show mrpackIndex;
import 'package:mc_localizer_flutter/core/modpack_share.dart' show shareManifestName;
import 'package:mc_localizer_flutter/core/modrinth_pack_export.dart';

void main() {
  late Directory tmp;
  late String modsDir;
  late String outPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mrpack_export_test');
    modsDir = '${tmp.path}${Platform.pathSeparator}mods'
      '${Platform.pathSeparator}';
    Directory(modsDir).createSync(recursive: true);
    File('${modsDir}hosted.jar').writeAsBytesSync(List<int>.filled(100, 1));
    File('${modsDir}local.jar').writeAsBytesSync(List<int>.filled(200, 2));
    outPath = '${tmp.path}${Platform.pathSeparator}out.mrpack';
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Map<String, dynamic> readIndex() {
    final archive = ZipDecoder().decodeBytes(File(outPath).readAsBytesSync());
    final entry = archive.files.firstWhere((f) => f.name == mrpackIndex);
    return jsonDecode(utf8.decode(entry.content as List<int>)) as Map<String, dynamic>;
  }

  Set<String> zipNames() => ZipDecoder()
      .decodeBytes(File(outPath).readAsBytesSync())
      .files
      .map((f) => f.name)
      .toSet();

  test('分享模式：files 空，所有 jar 进 overrides', () {
    final missing = exportModpack(const ModpackExportConfig(
      sourceInstanceDir: '/nonexistent/path/xyz',
      outputPath: '/tmp/out.mrpack',
      name: 'x',
      packVersion: '1',
      mcVersion: '1.20.1',
      loader: 'forge',
    ));
    expect(missing.ok, isFalse); // 找不到 mods 目录应失败

    final ok = exportModpack(ModpackExportConfig(
      sourceInstanceDir: tmp.path,
      outputPath: outPath,
      name: '测试包',
      packVersion: '1.0.0',
      mcVersion: '1.20.1',
      loader: 'forge',
      mode: ModpackExportMode.share,
    ));
    expect(ok.ok, isTrue, reason: ok.message);
    final idx = readIndex();
    expect(idx['files'], isEmpty);
    expect(zipNames(), contains('overrides/mods/hosted.jar'));
    expect(zipNames(), contains('overrides/mods/local.jar'));
    expect(zipNames(), contains(shareManifestName)); // 分享包带私有清单
  });

  test('上传模式：托管 mod 走 files[].downloads，未托管进 overrides', () {
    final hosted = <String, HostedMod>{
      'hosted.jar': HostedMod(
        fileName: 'hosted.jar',
        downloads: const ['https://cdn.modrinth.com/data/abc/versions/v1/hosted.jar'],
        sha1: 'a' * 40,
        sha512: 'b' * 128,
        fileSize: 100,
      ),
    };
    final res = exportModpack(ModpackExportConfig(
      sourceInstanceDir: tmp.path,
      outputPath: outPath,
      name: '上传包',
      packVersion: '1.0.0',
      mcVersion: '1.20.1',
      loader: 'neoforge',
      mode: ModpackExportMode.modrinth,
      hosted: hosted,
    ));
    expect(res.ok, isTrue, reason: res.message);
    final idx = readIndex();
    final files = idx['files'] as List;
    expect(files.length, 1);
    final f = files.first as Map<String, dynamic>;
    expect(f['path'], 'mods/hosted.jar');
    expect((f['downloads'] as List).first, contains('cdn.modrinth.com'));
    expect((f['hashes'] as Map)['sha512'], 'b' * 128);
    expect(f['fileSize'], 100);
    expect(idx['dependencies'], containsPair('neoforge', '*'));

    final names = zipNames();
    expect(names, contains('overrides/mods/local.jar'));
    expect(names, isNot(contains('overrides/mods/hosted.jar')));
    // 上传包不放私有清单，保持 Modrinth 可上传的干净结构。
    expect(names, isNot(contains(shareManifestName)));
  });

  test('includeConfig 把 config 收进 overrides', () {
    Directory('${tmp.path}${Platform.pathSeparator}config').createSync();
    File('${tmp.path}${Platform.pathSeparator}config${Platform.pathSeparator}options.txt')
        .writeAsStringSync('fullscreen:true');
    final res = exportModpack(ModpackExportConfig(
      sourceInstanceDir: tmp.path,
      outputPath: outPath,
      name: 'cfg',
      packVersion: '1',
      mcVersion: '1.20.1',
      loader: 'fabric',
      includeConfig: true,
    ));
    expect(res.ok, isTrue, reason: res.message);
    expect(zipNames(), contains('overrides/config/options.txt'));
  });
}
