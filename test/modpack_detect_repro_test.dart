// 诊断测试：复现「整合包汉化没识别整合包文件 / 识别成 0 Mods」。
// 用真实的 detectModpack 走完整识别链路，断言应识别出正确类型与 mod 数量。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:test/test.dart';

List<int> _zip(Map<String, String> entries) {
  final archive = Archive();
  for (final e in entries.entries) {
    final bytes = utf8.encode(e.value);
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  return ZipEncoder().encode(archive)!;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mp_repro'));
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

  final mrIndex = jsonEncode({
    'name': '测试整合包',
    'versionId': '1.0',
    'files': [
      {'path': 'mods/a.jar'},
      {'path': 'mods/b.jar'},
      {'path': 'mods/c.jar'},
    ],
  });
  final cfManifest = jsonEncode({
    'name': 'CF整合包',
    'version': '2.0',
    'files': [
      {'projectID': 1, 'fileID': 1},
      {'projectID': 2, 'fileID': 2},
    ],
  });

  test('mrpack 索引在根目录 → 识别为 Modrinth（基线，应通过）', () {
    final info = detectModpack(pack('root.mrpack', {mrpackIndex: mrIndex}));
    expect(info.kind, ModpackKind.mrpack, reason: info.error);
    expect(info.modCount, 3);
  });

  test('mrpack 索引在一级子目录 → 应识别为 Modrinth 而非 0 Mods', () {
    final info = detectModpack(pack('sub.mrpack', {'MyPack/$mrpackIndex': mrIndex}));
    expect(info.kind, ModpackKind.mrpack, reason: '子目录索引被漏判，退化成 ${info.kind}');
    expect(info.modCount, 3, reason: '清单型包无 mods/ 实体 jar，退化后必然 0 Mods');
  });

  test('CurseForge manifest 在一级子目录 → 应识别为 CurseForge 而非 0 Mods', () {
    final info = detectModpack(pack('subcf.zip', {'MyPack/manifest.json': cfManifest}));
    expect(info.kind, ModpackKind.curseforge, reason: info.error);
    expect(info.modCount, 2);
  });

  test('MCBBS 包 mcbbs.packmeta → 应识别而非 0 Mods', () {
    final info = detectModpack(pack('mcbbs.zip', {
      'mcbbs.packmeta': jsonEncode({'name': 'MCBBS包', 'files': []}),
    }));
    expect(info.kind, isNot(ModpackKind.zip), reason: 'mcbbs.packmeta 未被识别');
  });

  test('MultiMC 包 mmc-pack.json → 应识别而非 0 Mods', () {
    final info = detectModpack(pack('mmc.zip', {
      'mmc-pack.json': jsonEncode({'components': []}),
    }));
    expect(info.kind, isNot(ModpackKind.zip), reason: 'mmc-pack.json 未被识别');
  });

  test('HMCL 包 modpack.json → 应识别而非 0 Mods', () {
    final info = detectModpack(pack('hmcl.zip', {
      'modpack.json': jsonEncode({'name': 'HMCL包'}),
    }));
    expect(info.kind, isNot(ModpackKind.zip), reason: 'modpack.json 未被识别');
  });

  test('子目录索引能读出包名与 mod 数量（不只是类型）', () {
    final info = detectModpack(pack('named.mrpack', {'MyPack/$mrpackIndex': mrIndex}));
    expect(info.name, '测试整合包');
    expect(info.modCount, 3);
    expect(info.kindLabel, 'Modrinth 整合包');
  });

  test('zip 内清单用反斜杠路径也能识别', () {
    final info = detectModpack(
      pack('backslash.mrpack', {'MyPack\\$mrpackIndex': mrIndex}),
    );
    expect(info.kind, ModpackKind.mrpack, reason: info.error);
    expect(info.modCount, 3);
  });

  test('新增类型重打包仍输出 zip 而非 mrpack', () {
    for (final kind in [
      ModpackKind.mcbbs,
      ModpackKind.mmc,
      ModpackKind.hmcl,
      ModpackKind.curseforge,
    ]) {
      final out = modpackLocalizedOutputPath('/data/pack.zip', kind);
      expect(out.endsWith('_汉化.zip'), isTrue, reason: '$kind 输出 $out');
    }
    expect(
      modpackLocalizedOutputPath('/data/pack.mrpack', ModpackKind.mrpack)
          .endsWith('_汉化.mrpack'),
      isTrue,
    );
  });
}
